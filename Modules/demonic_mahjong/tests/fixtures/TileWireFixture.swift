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
                  attachmentPage.controls["handTileVariant"]?.variants?.count == 2,
                  "independent native attachment editors")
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
        try check(eventPage.controls["nextEventChoice"]?.choices?.count == 2,"two same-name choices remain distinct")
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
        print("demonic_mahjong_tile_wire_ok")
    }
}
