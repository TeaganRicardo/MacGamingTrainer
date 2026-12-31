import Foundation

enum TileWireFixture {
    private struct Failure: Error { let message: String }
    private static func check(_ condition: Bool, _ description: String) throws {
        guard condition else { throw Failure(message: description) }
    }
    static func run() throws {
        let owner = "0123456789abcdef0123456789abcdef"
        let deckOwner = "fedcba9876543210fedcba9876543210"
        func bytes(_ object: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: object) }
        func zone(_ owner: String, version: Int, rows: [[String: Int]]) -> [String: Any] {
            ["owner": owner, "version": version, "writable": true, "replaceAvailable": true, "faces": [1, 12, 34], "rows": rows]
        }
        func status(hand: [String: Any], deck: [String: Any]) -> [String: Any] {
            ["command": "status", "runtimeReady": true, "managerObservation": "present", "managerInstance": -1,
             "globalObservation": "present", "globalInstance": -2, "saveObservation": "present", "saveSlot": 0,
             "hasSaver": true, "currencyWritable": false, "tiles": ["hand": hand, "deck": deck]]
        }
        let h = zone(owner, version: 4, rows: [["instance": 17, "face": 1], ["instance": 23, "face": 1]])
        let d = zone(deckOwner, version: 7, rows: [["instance": 0, "face": 12], ["instance": 0, "face": 12]])
        let native = try JSONDecoder().decode(DemonicMahjongNativeStatus.self, from: bytes(status(hand: h, deck: d)))
        let request = try DemonicMahjongTiles.Request(command: "replace_hand_tile",
            fields: ["tileOwner": .string(owner), "tile": .string("\(owner):4:1:23:1"), "kind": .string("34")])
        let mutation = try request.mutation()
        try check(mutation.admits(native) && String(decoding: mutation.packet, as: UTF8.self) ==
                  "replace_hand_tile:\(owner):4:1:23:1:34", "exact physical instance among same-face hand entries")
        let edited = zone(owner, version: 4, rows: [["instance": 17, "face": 1], ["instance": 23, "face": 34]])
        let receipt: [String: Any] = ["command": "replace_hand_tile", "owner": owner, "selection": "4:1:23:1:34",
            "requested": 34, "actual": 34, "status": status(hand: edited, deck: d)]
        guard let reply = mutation.decode(try bytes(receipt)) else { throw Failure(message: "exact hand readback") }
        let replacement = request.replacement(reply.status.tiles)
        try check(replacement?.previous == "\(owner):4:1:23:1" && replacement?.successor == "\(owner):4:1:23:34",
                  "same physical hand object only has exact successor")
        let wrong = zone(owner, version: 4, rows: [["instance": 17, "face": 34], ["instance": 23, "face": 1]])
        try check(mutation.decode(try bytes(receipt.merging(["status": status(hand: wrong, deck: d)]) { _,new in new })) == nil,
                  "wrong equal-face object is not accepted")
        try check(DemonicMahjongTiles.Request.recoveryExpectation(method: mutation.method, context: mutation.proofContext)?
            .decode(try bytes(receipt)) != nil, "retained exact hand proof")
        let remove = try DemonicMahjongTiles.Request(command: "remove_deck_tile",
            fields: ["tileOwner": .string(deckOwner), "tile": .string("\(deckOwner):7:1:0:12")]).mutation()
        try check(remove.admits(native), "exact ordered occurrence in a duplicated wall")
        let deckEdit = try DemonicMahjongTiles.Request(command: "replace_deck_tile",
            fields: ["tileOwner": .string(deckOwner), "tile": .string("\(deckOwner):7:0:0:12"), "kind": .string("34")])
        let deckReplace = try deckEdit.mutation()
        try check(deckReplace.admits(native), "exact deck index replacement")
        let afterReplace = zone(deckOwner, version: 8, rows: [["instance": 0, "face": 34], ["instance": 0, "face": 12]])
        let deckReplaceReceipt: [String: Any] = ["command": "replace_deck_tile", "owner": deckOwner,
            "selection": "7:0:0:12:34", "requested": 34, "actual": 34, "status": status(hand: h, deck: afterReplace)]
        guard let deckReply = deckReplace.decode(try bytes(deckReplaceReceipt)) else {
            throw Failure(message: "same deck index and owner readback")
        }
        try check(deckEdit.replacement(deckReply.status.tiles)?.successor == "\(deckOwner):8:0:0:34",
                  "exact edited deck ordinal is retained")
        let wrongDeck = zone(deckOwner, version: 8, rows: [["instance": 0, "face": 12], ["instance": 0, "face": 34]])
        try check(deckReplace.decode(try bytes(deckReplaceReceipt.merging(["status": status(hand: h, deck: wrongDeck)]) { _,new in new })) == nil,
                  "same face at wrong ordinal is not accepted")
        let added = try DemonicMahjongTiles.Request(command: "add_deck_tile",
            fields: ["tileOwner": .string(deckOwner), "tileVersion": .integer(7), "kind": .string("34")]).mutation()
        try check(added.admits(native), "actual current wall catalog permits exact add")
        let stale = zone(deckOwner, version: 8, rows: [["instance": 0, "face": 12], ["instance": 0, "face": 12]])
        let changed = try JSONDecoder().decode(DemonicMahjongNativeStatus.self, from: bytes(status(hand: h, deck: stale)))
        try check(!remove.admits(changed) && !added.admits(changed), "wall generation retires old commands")
        let attachmentHand = h.merging(["attachmentsAvailable": true, "variants": [1], "spirits": [10014],
            "rows": [["instance": 17, "face": 1, "variant": 1, "spirit": 0],
                     ["instance": 23, "face": 1, "variant": 0, "spirit": 0]]]) { _,new in new }
        let attachmentStatus = try JSONDecoder().decode(DemonicMahjongNativeStatus.self, from: bytes(status(hand: attachmentHand, deck: d)))
        let spiritEdit = try DemonicMahjongTiles.Request(command: "set_hand_tile_spirit",
            fields: ["tileOwner": .string(owner), "tile": .string("\(owner):4:0:17:1"), "spirit": .string("10014")]).mutation()
        try check(spiritEdit.admits(attachmentStatus), "native spirit catalog and exact physical owner")
        let wrongType = try DemonicMahjongTiles.Request(command: "set_hand_tile_variant",
            fields: ["tileOwner": .string(owner), "tile": .string("\(owner):4:0:17:1"), "variant": .string("10014")]).mutation()
        try check(!wrongType.admits(attachmentStatus), "spirit is not a Bao variant")
        let spiritAfter = attachmentHand.merging(["rows": [["instance": 17, "face": 1, "variant": 1, "spirit": 10014],
            ["instance": 23, "face": 1, "variant": 0, "spirit": 0]]]) { _,new in new }
        let spiritReceipt: [String: Any] = ["command":"set_hand_tile_spirit", "owner":owner, "selection":"4:0:17:1:10014",
            "requested":10014,"actual":10014,"status":status(hand:spiritAfter,deck:d)]
        try check(spiritEdit.decode(try bytes(spiritReceipt)) != nil, "exact selected hand spirit proof")
        var attachmentPage = WorkbenchState(connected: true, controls: [:])
        DemonicMahjongTiles.project(&attachmentPage, status: attachmentStatus.tiles, writable: true)
        try check(attachmentPage.controls["setHandTileSpirit"]?.allowedSubjects?.count == 2 &&
                  attachmentPage.controls["handTileVariant"]?.variants?.count == 2 &&
                  attachmentPage.controls["handTileInstance"]?.choices?.first?.detailNames?["zh-CN"]?.isEmpty == false &&
                  attachmentPage.lists?["mahjong-hand-faces"]?.first?.section?.key == "demonicMahjong.tileSuit.characters",
                  "independent native attachment editors with hand attachment detail and suit sections")
        let sizedHand = h.merging(["addHandAvailable": true, "removeHandAvailable": false]) { _,new in new }
        let sized = try JSONDecoder().decode(DemonicMahjongNativeStatus.self, from: bytes(status(hand: sizedHand, deck: d)))
        let handAdd = try DemonicMahjongTiles.Request(command: "add_hand_tile",
            fields: ["tileOwner": .string(owner), "tileVersion": .integer(4), "kind": .string("34")]).mutation()
        let handRemove = try DemonicMahjongTiles.Request(command: "remove_hand_tile",
            fields: ["tileOwner": .string(owner), "tile": .string("\(owner):4:1:23:1")]).mutation()
        try check(handAdd.admits(sized) && !handRemove.admits(sized), "native legal hand capacity gates independently")
        let handAdded = zone(owner, version: 5, rows: [["instance": 17, "face": 1], ["instance": 42, "face": 34], ["instance": 23, "face": 1]])
        let addReceipt: [String: Any] = ["command":"add_hand_tile", "owner":owner, "selection":"4:-1:0:0:34",
            "requested":34,"actual":34,"status":status(hand:handAdded,deck:d)]
        try check(handAdd.decode(try bytes(addReceipt)) != nil, "native verified sorted addition")
        let handRemoved = zone(owner, version: 5, rows: [["instance": 17, "face": 1]])
        let removeReceipt: [String: Any] = ["command":"remove_hand_tile", "owner":owner, "selection":"4:1:23:1:0",
            "requested":1,"actual":1,"status":status(hand:handRemoved,deck:d)]
        try check(handRemove.decode(try bytes(removeReceipt)) != nil, "removed the selected physical ID")
        let pendingDraw = "11111111111111111111111111111111"
        let pendingEvent = "22222222222222222222222222222222"
        func drawStatus(_ target: Int, _ drawState: String) -> [String: Any] {
            status(hand: h, deck: d).merging(["nextDraw": ["owner": deckOwner, "version": 7,
                "available": true, "target": target, "state": drawState, "faces": [12,34],
                "pendingOwner": drawState == "armed" ? pendingDraw as Any : NSNull(),
                "pendingVersion": drawState == "armed" ? 7 as Any : NSNull()]]) { _,new in new }
        }
        let drawNative = try JSONDecoder().decode(DemonicMahjongNativeStatus.self, from: bytes(drawStatus(0, "idle")))
        let draw = try DemonicMahjongNextDraw.Request(command: "next_player_draw",
            fields: ["nextDrawOwner": .string(deckOwner), "nextDrawVersion": .integer(7), "face": .string("34")]).mutation()
        try check(draw.admits(drawNative), "actual current wall face permits ordinary next draw")
        let drawReceipt: [String: Any] = ["command":"next_player_draw", "owner":deckOwner, "requested":34,
            "actual":34,"status":drawStatus(34,"armed")]
        try check(draw.decode(try bytes(drawReceipt)) != nil, "arranged receipt is not future effect")
        try check(draw.decode(try bytes(drawReceipt.merging(["status":drawStatus(34,"applied")]) { _,new in new })) == nil,
                  "reject mismatched immediate outcome")
        var drawPage = WorkbenchState(connected: true, controls: [:])
        DemonicMahjongNextDraw.project(&drawPage, status: drawNative.nextDraw, writable: true)
        try check(drawPage.controls["nextDrawChoice"]?.choices?.count == 2, "idle selector only actual wall faces")
        let readyStatus = drawStatus(0, "idle").merging(["nextDraw": [
            "owner": deckOwner, "version": 7, "available": true, "target": 0,
            "state": "idle", "faces": [12,34], "legalAvailable": true]]) { _,new in new }
        let legalNative = try JSONDecoder().decode(DemonicMahjongNativeStatus.self, from: bytes(readyStatus))
        let readyDraw = try DemonicMahjongNextDraw.Request(command: "next_player_draw",
            fields: ["nextDrawOwner": .string(deckOwner), "nextDrawVersion": .integer(7), "face": .string("35")]).mutation()
        try check(!readyDraw.admits(drawNative) && readyDraw.admits(legalNative), "real native legal-ready capability only")
        DemonicMahjongNextDraw.project(&drawPage, status: legalNative.nextDraw, writable: true)
        try check(drawPage.controls["nextDrawChoice"]?.choices?.contains { $0.id == "35" } == true,
                  "native legal draw choice exposed")
        func noWall(_ target: Int, _ state: String) -> [String: Any] {
            status(hand: h, deck: d).merging(["nextDraw": ["owner": NSNull(), "version": 0,
                "available": false, "target": target, "state": state, "faces": [],
                "pendingOwner": state == "armed" ? pendingDraw as Any : NSNull(),
                "pendingVersion": state == "armed" ? 7 as Any : NSNull()]]) { _,new in new }
        }
        let blockedWall = try JSONDecoder().decode(DemonicMahjongNativeStatus.self, from: bytes(noWall(34, "armed")))
        let clearDraw = try DemonicMahjongNextDraw.Request(command: "next_player_draw",
            fields: ["nextDrawOwner": .string(pendingDraw), "nextDrawVersion": .integer(7), "face": .string("0")]).mutation()
        try check(clearDraw.admits(blockedWall) && !clearDraw.admits(drawNative), "clear exact queued draw even when wall unavailable")
        let staleDraw = try DemonicMahjongNextDraw.Request(command: "next_player_draw",
            fields: ["nextDrawOwner": .string(deckOwner), "nextDrawVersion": .integer(7), "face": .string("0")]).mutation()
        try check(!staleDraw.admits(blockedWall), "old wall authority cannot cancel a different pending draw")
        DemonicMahjongNextDraw.project(&drawPage,status:blockedWall.nextDraw,writable:true)
        try check(drawPage.controls["nextPlayerDraw"]?.latched == true &&
                  drawPage.controls["nextPlayerDraw"]?.binding?["nextDrawOwner"] == .string(pendingDraw) &&
                  drawPage.controls["nextDrawChoice"]?.value == .string("0") &&
                  drawPage.controls["nextDrawChoice"]?.inputEnabled == false,
                  "same-row Cancel freezes queued tile with exact pending token")
        let clearReceipt: [String: Any] = ["command":"next_player_draw","owner":pendingDraw,
            "requested":0,"actual":0,"status":noWall(0,"idle")]
        try check(clearDraw.decode(try bytes(clearReceipt)) != nil, "clear proof requires nested idle")
        func eventStatus(_ target: Int, _ term: String?, _ state: String, _ available: Bool) -> [String: Any] {
            status(hand: h, deck: d).merging(["eventChoice": [
                "owner": deckOwner, "version": 4, "available": available,
                "target": target, "term": term.map { $0 as Any } ?? NSNull(), "state": state,
                "pendingOwner":state == "armed" ? pendingEvent as Any:NSNull(),
                "pendingVersion":state == "armed" ? 4 as Any:NSNull(),
                "choices": available ? [["index": 2, "term": "MapEventNode/Name_23"],
                                        ["index": 3, "term": "MapEventNode/Name_24"]] : []]]) { _,new in new }
        }
        let eventNative = try JSONDecoder().decode(DemonicMahjongNativeStatus.self,
            from: bytes(eventStatus(-1, nil, "idle", true)))
        let event = try DemonicMahjongEventChoice.Request(command: "next_event", fields: [
            "eventOwner": .string(deckOwner), "eventVersion": .integer(4), "event": .string("2:MapEventNode/Name_23")]).mutation()
        try check(event.admits(eventNative), "exact same-name event row")
        let wrongEvent = try DemonicMahjongEventChoice.Request(command: "next_event", fields: [
            "eventOwner": .string(deckOwner), "eventVersion": .integer(4), "event": .string("2:MapEventNode/Name_24")]).mutation()
        try check(!wrongEvent.admits(eventNative), "same label is not exact native event identity")
        let eventReceipt: [String: Any] = ["command":"next_event","owner":deckOwner,"requested":2,"actual":2,
            "status":eventStatus(2,"MapEventNode/Name_23","armed",false)]
        try check(event.decode(try bytes(eventReceipt)) != nil, "proof-only native event receipt")
        try check(event.decode(try bytes(eventReceipt.merging([
            "status":eventStatus(2,"MapEventNode/Name_24","armed",false)]){_,new in new})) == nil,
            "same-named wrong term is not retained proof")
        try check(event.decode(try bytes(eventReceipt.merging([
            "status":eventStatus(2,"MapEventNode/Name_23","applied",false)]){_,new in new})) == nil,
            "queue receipt is not effect")
        var eventPage = WorkbenchState(connected:true,controls:[:])
        DemonicMahjongEventChoice.project(&eventPage,status:eventNative.eventChoice,writable:true)
        try check(eventPage.controls["nextEventChoice"]?.choices?.count == 2 &&
                  eventPage.controls["nextEventChoice"]?.choices?[0].detail?.first?.arguments == ["23"] &&
                  eventPage.controls["nextEventChoice"]?.choices?[1].detail?.first?.arguments == ["24"],
                  "two same-name choices remain distinct with disambiguating detail")
        var offlineEventPage = WorkbenchState(connected:false,controls:[:])
        DemonicMahjongEventChoice.project(&offlineEventPage,status:nil,writable:false)
        try check(offlineEventPage.controls["nextEventChoice"]?.choices?.count == 32 &&
                  offlineEventPage.controls["nextEventChoice"]?.choices?.allSatisfy({ $0.browsable == true && $0.enabled == false }) == true &&
                  offlineEventPage.controls["nextEvent"]?.binding == nil,
                  "detached random event catalog is browsable without granting mutation")
        let queuedEvent = try JSONDecoder().decode(DemonicMahjongNativeStatus.self,from:bytes(eventStatus(2,"MapEventNode/Name_23","armed",false)))
        DemonicMahjongEventChoice.project(&eventPage,status:queuedEvent.eventChoice,writable:true)
        try check(eventPage.controls["nextEvent"]?.latched == true &&
                  eventPage.controls["nextEvent"]?.binding?["eventOwner"] == .string(pendingEvent) &&
                  eventPage.controls["nextEventChoice"]?.value == .string("-1") &&
                  eventPage.controls["nextEventChoice"]?.inputEnabled == false,
                  "same-row event Cancel freezes exact current event selection")
        let clearEvent = try DemonicMahjongEventChoice.Request(command:"next_event",fields:[
            "eventOwner":.string(pendingEvent),"eventVersion":.integer(4),"event":.string("-1")]).mutation()
        let staleEvent = try DemonicMahjongEventChoice.Request(command:"next_event",fields:[
            "eventOwner":.string(deckOwner),"eventVersion":.integer(4),"event":.string("-1")]).mutation()
        try check(clearEvent.admits(queuedEvent) && !clearEvent.admits(eventNative) && !staleEvent.admits(queuedEvent),
                  "only exact queued native event token can cancel")
        let clearEventReceipt:[String:Any] = ["command":"next_event","owner":pendingEvent,
            "requested":-1,"actual":-1,"status":eventStatus(-1,nil,"idle",false)]
        try check(clearEvent.decode(try bytes(clearEventReceipt)) != nil,"event cancellation verifies terminal idle")
        var page = WorkbenchState(connected: true, controls: [:])
        DemonicMahjongTiles.project(&page, status: native.tiles, writable: true)
        try check(page.controls["handTileInstance"]?.choices?.count == 2 &&
                  page.controls["deckTileInstance"]?.choices?.count == 2 &&
                  page.controls["replaceHandTile"]?.allowedSubjects?.count == 2 &&
                  page.controls["removeDeckTile"]?.allowedSubjects?.count == 2 &&
                  page.controls["replaceDeckTile"]?.allowedSubjects?.count == 2 &&
                  page.controls["addDeckTile"]?.binding?["tileVersion"] == .integer(7),
                  "actual physical choices and scoped bindings")
        try catalogBrowse()
        try preferences()
        print("demonic_mahjong_tile_wire_ok")
    }

    private static func catalogBrowse() throws {
        let term="Offering/Individual/1_00d433c943a00554fb9c061bff62a072/Name"
        let relic="Relic/Individual/1_39d00f5e0bea4e1479105b27e80d1685/Name"
        let names=[term:["en":"Tribute lv.2","zh-CN":"祭品 Lv.2"],relic:["en":"Bamboo Basket","zh-CN":"竹餐篮"]]
        var state=WorkbenchState(connected:false,controls:[:])
        DemonicMahjongTiles.project(&state,status:nil,writable:false)
        DemonicMahjongMapRelics.project(&state,status:nil,writable:false,names:names,idTerms:["1":relic])
        DemonicMahjongMapOfferings.project(&state,status:nil,writable:false,names:names,
            catalog:.init(capacity:[:],offeringLevels:["1":[term]]))
        for (input, action, count) in [("addHandTileChoice","addHandTile",34),
                ("addDeckTileChoice","addDeckTile",34),("acquireRelicChoice","acquireRelic",1),
                ("acquireOfferingChoice","acquireOffering",1)] {
            let choices=state.controls[input]?.choices ?? []
            try check(choices.count==count && choices.allSatisfy{$0.id.hasPrefix("catalog:") && $0.enabled==false && $0.browsable==true} &&
                state.controls[input]?.selected==nil && state.controls[action]?.binding==nil && state.controls[action]?.issue != nil,
                "detached catalog labels cannot authorize a native mutation")
        }
        let tribute=state.controls["acquireOfferingChoice"]?.choices?.first
        try check(tribute?.names?["en"]=="Tribute" && tribute?.names?["zh-CN"]=="祭品" && tribute?.detail?.count==2,
                  "exact same level is muted detail in both languages")
        let divergent=DemonicMahjongInventory.catalogChoice(id:"x",names:["en":"Name lv.1","zh-CN":"名称 lv.2"])
        try check(divergent.names?["en"]=="Name lv.1" && divergent.detail==nil,
                  "do not invent a level when actual localization disagrees")
    }

    private static func preferences() throws {
        let healthOwner = "33333333333333333333333333333333"
        let goldOwner = "44444444444444444444444444444444"
        let otherOwner = "55555555555555555555555555555555"
        func bytes(_ value:[String:Any]) throws -> Data { try JSONSerialization.data(withJSONObject:value) }
        func raw(health:Bool = false,gold:Int = 100,speed:Double = 1.0,ownerAvailable:Bool = true,changedOwner:Bool = false) -> [String:Any] {
            ["command":"status","runtimeReady":true,"managerObservation":"present","managerInstance":7,
             "globalObservation":"absent","saveObservation":"absent","hasSaver":false,"currencyWritable":false,
             "healthGuardOwner":ownerAvailable ? (changedOwner ? otherOwner:healthOwner) as Any:NSNull(),
             "healthGuardAvailable":ownerAvailable,"healthGuardEnabled":health,"healthGuard":ownerAvailable ? health as Any:NSNull(),
             "goldMultiplierOwner":ownerAvailable ? goldOwner as Any:NSNull(),"goldMultiplierAvailable":ownerAvailable,
             "goldMultiplierPoints":gold,"goldMultiplierActive":ownerAvailable ? (gold != 100) as Any:NSNull(),
             "speedAvailable":true,"speed":speed]
        }
        func decode(_ value:[String:Any]) throws -> DemonicMahjongNativeStatus {
            try JSONDecoder().decode(DemonicMahjongNativeStatus.self,from:bytes(value))
        }
        let defaultSettings = DemonicMahjongSettings()
        let settings = defaultSettings
            .applying(.init(key:.speedPoints,points:175))
            .applying(.init(key:.infiniteHealth,points:1))
            .applying(.init(key:.coinMultiplierPoints,points:150))
        let restored = try DemonicMahjongSettings(fields:settings.fields)
        try check(restored == settings && restored.speedPoints == 175,"full reusable preference round trip")
        let legacy = try DemonicMahjongSettings(fields:["speedPoints":.integer(125)])
        try check(legacy.speedPoints == 125 && legacy.value(.infiniteHealth) == 0 &&
                  legacy.value(.infiniteDraws) == 0 && legacy.value(.infiniteWinSlots) == 0,
                  "earlier speed-only settings migrate defaults")
        let legacyTwelve: BackendFields = [
            "speedPoints": .integer(150), "infiniteHealth": .bool(true), "infiniteSoul": .bool(false),
            "infiniteGold": .bool(true), "keepOfferings": .bool(false), "freeMetaPurchases": .bool(false),
            "infiniteAltarRerolls": .bool(false), "opponentNoScore": .bool(false),
            "coinMultiplierPoints": .integer(100), "finalScorePoints": .integer(100),
            "ordinaryScorePoints": .integer(100), "independentScorePoints": .integer(100)
        ]
        let migratedTwelve = try DemonicMahjongSettings(fields: legacyTwelve)
        try check(migratedTwelve.speedPoints == 150 && migratedTwelve.value(.infiniteHealth) == 1 &&
                  migratedTwelve.value(.infiniteDraws) == 0 && migratedTwelve.value(.infiniteWinSlots) == 0,
                  "earlier 12-key settings migrate cleanly to include draw/win count guards")
        let drawDelta = try DemonicMahjongSettings.delta(command: "set_match_count_guard",
            fields: ["counter": .string("draws"), "locked": .bool(true)])
        let winDelta = try DemonicMahjongSettings.delta(command: "set_match_count_guard",
            fields: ["counter": .string("wins"), "locked": .bool(true)])
        try check(drawDelta == .init(key: .infiniteDraws, points: 1) && winDelta == .init(key: .infiniteWinSlots, points: 1),
                  "draw and win-slot locks accept offline reusable preference deltas")
        try check(settings.fields["nextDrawOwner"]==nil && settings.fields["baseScoreTarget"]==nil &&
                  settings.fields["oneHealthChallenge"]==nil,"no owner-bound values, challenge or one-shot persisted")
        let offline = try DemonicMahjongSettings.delta(command:"set_match_guard",fields:["vital":.string("health"),"enabled":.bool(true)])
        let fixed = try DemonicMahjongSettings.delta(command:"set_score_effect",fields:["effect":.string("base"),"value":.integer(800)])
        let factor = try DemonicMahjongSettings.delta(command:"set_score_preference",fields:["effect":.string("final"),"value":BackendValue(number:1.5)])
        try check(offline == .init(key:.infiniteHealth,points:1) && fixed==nil && factor == .init(key:.finalScorePoints,points:150),
                  "offline stable settings accepted, fixed targets excluded")
        do {
            _ = try DemonicMahjongSettings.delta(command:"set_score_preference",fields:["effect":.string("base"),"value":.integer(800)])
            throw Failure(message:"fixed target incorrectly admitted as reusable preference")
        } catch is WorkerFailure {}
        let initial = try decode(raw())
        let plan = try settings.restorationPlan(status:initial)
        try check(plan.count == 3 && plan.first?.0.key == .speedPoints && !settings.isSatisfied(status:initial),
                  "serial restore uses exactly known available domains")
        let inconsistent = try decode(raw().merging(["healthGuardOwner":"unknown"]) { _,new in new })
        let unaffected = try settings.restorationPlan(status:inconsistent)
        try check(unaffected.map{ $0.0.key } == [.speedPoints,.coinMultiplierPoints],
                  "one inconsistent native domain cannot suppress unrelated preference restoration")
        let inconsistentHeld = try decode(raw(health:true).merging([
            "healthGuardOwner":"unknown","healthGuard":NSNull()
        ]) { _,new in new })
        try check(!defaultSettings.isSatisfied(status:inconsistentHeld),
                  "inconsistent owner with observed held effect is not positively neutral")
        try check(try defaultSettings.restorationPlan(status:inconsistentHeld).isEmpty,
                  "pending release cannot authorize a write through an inconsistent owner")
        let consistentHeld = try decode(raw(health:true,ownerAvailable:false))
        let releasePlan = try defaultSettings.restorationPlan(status:consistentHeld)
        try check(releasePlan.count == 1 && releasePlan.first?.0 == .init(key:.infiniteHealth,points:0),
                  "release waits for consistent readback, not a new active owner")
        let ownerless = try decode(raw(ownerAvailable:false))
        let available = try settings.restorationPlan(status:ownerless)
        try check(available.count == 1 && available.first?.0.key == .speedPoints && !settings.isSatisfied(status:ownerless),
                  "unavailable current owner remains pending; old identity is never reconstructed")
        guard let aggregate = try DemonicMahjongRestorePreferences.mutation(plan:plan) else { throw Failure(message:"aggregate preference packet") }
        try check(aggregate.persistentSpeedTarget == 175 &&
                  DemonicMahjongRestorePreferences.recoveryExpectation(aggregate.proofContext)?.persistentSpeedTarget == 175,
                  "aggregate tracks possible native speed ownership before ACK")
        let sources = String(decoding:aggregate.packet,as:UTF8.self).split(separator:"\n").map(String.init)
        try check(sources == ["restore_preferences:","speed:175","match_guard:\(healthOwner):health:1","gold_multiplier:\(goldOwner):150"],
                  "one aggregate native command carries exact current owners")
        try check(aggregate.admits(initial) && !aggregate.admits(try decode(raw(changedOwner:true))),"stale aggregate owner refused before send")
        try check(DemonicMahjongSettings.recoveryDelta(mutation:plan[1].1) == .init(key:.infiniteHealth,points:1) &&
                  DemonicMahjongRestorePreferences.recoveredSettings(context:aggregate.proofContext)==nil,
                  "reconnect aggregate is not a new accepted setting")
        guard let explicitProfile=try DemonicMahjongRestorePreferences.mutation(plan:plan,acceptedSettings:settings) else {
            throw Failure(message:"explicit profile recovery context")
        }
        try check(DemonicMahjongRestorePreferences.recoveredSettings(context:explicitProfile.proofContext)==settings,
                  "explicit profile snapshot includes all reusable preferences, never native owners")
        let receiptEntries:[[String:Any]] = [
            ["source":sources[1],"outcome":"confirmed","receipt":["command":"speed","owner":"process","requested":175,"actual":175]],
            ["source":sources[2],"outcome":"confirmed","receipt":["command":"match_guard","owner":healthOwner,"vital":"health","requested":1,"actual":1]],
            ["source":sources[3],"outcome":"confirmed","receipt":["command":"gold_multiplier","owner":goldOwner,"requested":150,"actual":150]]]
        let receipt:[String:Any] = ["command":"restore_preferences","entries":receiptEntries,"status":raw(health:true,gold:150,speed:1.75)]
        guard let proved = aggregate.decode(try bytes(receipt)) else { throw Failure(message:"exact aggregate preference receipt") }
        try check(settings.isSatisfied(status:proved.status),"all native settings confirmed")
        try check(DemonicMahjongRestorePreferences.recoveryExpectation(aggregate.proofContext)?.decode(try bytes(receipt)) != nil,
                  "exact retained aggregate owner proof")
        var partial = receiptEntries
        partial[1] = ["source":sources[2],"outcome":"not_started"]
        let partialReceipt:[String:Any] = ["command":"restore_preferences","entries":partial,"status":raw(gold:150,speed:1.75)]
        guard let partialProof = aggregate.decode(try bytes(partialReceipt)) else { throw Failure(message:"definite no-start aggregate member") }
        try check(!settings.isSatisfied(status:partialProof.status),"definite refusal retains pending preference, not success")
        partial[1] = ["source":sources[2],"outcome":"unconfirmed"]
        try check(aggregate.decode(try bytes(["command":"restore_preferences","entries":partial,"status":raw(gold:150,speed:1.75)])) == nil,
                  "unconfirmed aggregate sub-write cannot be successful")
        try check(aggregate.decode(try bytes(receipt.merging(["status":raw(health:true,gold:150,speed:1.75,changedOwner:true)]){_,new in new})) == nil,
                  "wrong final native owner is not exact proof")
        var page = WorkbenchState(connected:false,controls:[:])
        settings.project(&page,status:nil,writable:false)
        try check(page.controls["infiniteHealth"]?.value == .bool(true) && page.controls["infiniteHealth"]?.active == nil &&
                  page.controls["gameSpeed"]?.value == BackendValue(number:1.75) && page.controls["gameSpeed"]?.readback?.value == nil,
                  "detached saved preference has no effect proof")
        page = WorkbenchState(connected:true,controls:[:])
        DemonicMahjongGuards.project(&page,status:initial,writable:true)
        DemonicMahjongGoldMultiplier.project(&page,status:initial,writable:true)
        DemonicMahjongSpeed.project(&page,status:initial,writable:true,desiredPoints:settings.speedPoints)
        settings.project(&page,status:initial,writable:true)
        try check(page.controls["infiniteHealth"]?.value == .bool(true) && page.controls["infiniteHealth"]?.active != true &&
                  page.controls["gameSpeed"]?.value == BackendValue(number:1.75) &&
                  page.controls["gameSpeed"]?.readback?.value == BackendValue(number:1),
                  "connected pending configuration is distinct from actual engine coefficient")
    }
}
