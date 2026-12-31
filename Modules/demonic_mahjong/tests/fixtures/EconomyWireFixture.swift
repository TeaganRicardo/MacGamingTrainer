import Foundation

enum EconomyWireFixture {
    private struct Failure: Error { let message: String }
    private static func check(_ condition: Bool, _ description: String) throws {
        guard condition else { throw Failure(message: description) }
    }

    static func run() throws {
        let owner = "0123456789abcdef0123456789abcdef"
        let other = "fedcba9876543210fedcba9876543210"
        func bytes(_ object: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: object) }
        let economy: [String: Any] = [
            "coins": ["owner": owner, "value": 42, "minimum": 0, "maximum": 16_777_216],
            "spiritSlots": ["owner": other, "value": 4, "minimum": 2, "maximum": 6],
            "drawsPerTurn": ["owner": owner, "value": 3, "minimum": 0, "maximum": 99],
        ]
        func native(_ fields: [String: Any]) -> [String: Any] {
            ["command": "status", "runtimeReady": true, "managerObservation": "present", "managerInstance": -1,
             "globalObservation": "present", "globalInstance": -2, "saveObservation": "present", "saveSlot": 0,
             "hasSaver": true, "currencyWritable": false, "economy": fields]
        }
        let status = try JSONDecoder().decode(DemonicMahjongNativeStatus.self, from: bytes(native(economy)))
        let edit = try DemonicMahjongEconomy.Request(["field": .string("coins"), "economyOwner": .string(owner), "value": .integer(42)]).mutation()
        try check(edit.admits(status) && String(decoding: edit.packet, as: UTF8.self) == "map_economy:\(owner):coins:42",
                  "map economy exact owner and integer value")
        let wrong = try DemonicMahjongEconomy.Request(["field": .string("coins"), "economyOwner": .string(other), "value": .integer(42)]).mutation()
        let occupied = try DemonicMahjongEconomy.Request(["field": .string("spiritSlots"), "economyOwner": .string(other), "value": .integer(1)]).mutation()
        let overCap = try DemonicMahjongEconomy.Request(["field": .string("spiritSlots"), "economyOwner": .string(other), "value": .integer(7)]).mutation()
        try check(!wrong.admits(status) && !occupied.admits(status) && !overCap.admits(status),
                  "wrong owner, occupied slots and game config cap are refused")
        var rejected = false
        do { _ = try DemonicMahjongEconomy.Request(["field": .string("coins"), "economyOwner": .string(owner), "value": .integer(16_777_217)]) }
        catch { rejected = true }
        try check(rejected, "coin Single representable unit-integer range")

        let receipt: [String: Any] = ["command": "map_economy", "field": "coins", "owner": owner, "requested": 42,
                                      "actual": 42, "status": native(economy)]
        try check(edit.decode(try bytes(receipt)) != nil, "exact fresh map readback")
        for patch: [String: Any] in [
            ["owner": other], ["field": "spiritSlots"], ["actual": 43],
            ["status": native(economy.merging(["coins": ["owner": other, "value": 42, "minimum": 0, "maximum": 16_777_216]]) { _, new in new })],
            ["status": native(economy.merging(["coins": ["owner": owner, "value": 43, "minimum": 0, "maximum": 16_777_216]]) { _, new in new })],
        ] {
            try check(edit.decode(try bytes(receipt.merging(patch) { _, new in new })) == nil,
                       "reject wrong receipt owner, subject or fresh actual reading")
        }
        let draw = try DemonicMahjongEconomy.Request(["field": .string("drawsPerTurn"), "economyOwner": .string(owner), "value": .integer(6)]).mutation()
        var afterDraw = economy
        afterDraw["drawsPerTurn"] = ["owner": owner, "value": 6, "minimum": 0, "maximum": 99]
        let drawReceipt: [String: Any] = ["command": "map_economy", "field": "drawsPerTurn", "owner": owner, "requested": 6,
                                           "actual": 6, "status": native(afterDraw)]
        try check(draw.admits(status) && draw.decode(try bytes(drawReceipt)) != nil,
                  "per-turn allocation uses exact active-run mirror and readback")
        try check(draw.decode(try bytes(drawReceipt.merging(["status": native(economy)]) { _, new in new })) == nil,
                  "unchanged allocation is not successful readback")
        try check(DemonicMahjongEconomy.Request.recoveryExpectation(draw.proofContext)?.decode(try bytes(drawReceipt)) != nil,
                  "retained per-turn allocation proof")
        let recovery = DemonicMahjongEconomy.Request.recoveryExpectation(edit.proofContext)
        try check(recovery?.packet == edit.packet && recovery?.decode(try bytes(receipt)) != nil,
                  "historical exact retained economy proof")
        var page = WorkbenchState(connected: true, controls: ["offeringSlots": .init(value: .integer(3), issue: .init("demonicMahjong.issue.matchUnavailable"))])
        DemonicMahjongEconomy.project(&page, status: status.economy, writable: true)
        try check(page.controls["coins"]?.value == .integer(42) &&
                  page.controls["coins"]?.binding == ["economyOwner": .string(owner)] &&
                  page.controls["spiritSlots"]?.minimum == .integer(2) &&
                  page.controls["spiritSlots"]?.ceiling == .integer(6) &&
                  page.controls["offeringSlots"]?.binding == nil,
                  "map owner grants only its own observed values and preserves separate read-only capacity")
        DemonicMahjongEconomy.project(&page, status: status.economy, writable: false)
        try check(page.controls["coins"]?.binding == nil && page.controls["coins"]?.issue != nil,
                  "observation does not grant mutation after loss of write authority")
        let multiplierStatusFields = native(economy).merging([
            "goldMultiplierOwner": owner, "goldMultiplierAvailable": true,
            "goldMultiplierPoints": 100, "goldMultiplierActive": false
        ]) { _, new in new }
        let multiplierStatus = try JSONDecoder().decode(DemonicMahjongNativeStatus.self,
            from: bytes(multiplierStatusFields))
        let multiplier = try DemonicMahjongGoldMultiplier.Request([
            "goldMultiplierOwner": .string(owner), "value": .real(1.75)
        ]).mutation()
        try check(multiplier.admits(multiplierStatus) &&
                  String(decoding: multiplier.packet, as: UTF8.self) == "gold_multiplier:\(owner):175",
                  "exact positive native coin factor")
        let activeMultiplier = multiplierStatusFields.merging([
            "goldMultiplierPoints": 175, "goldMultiplierActive": true
        ]) { _, new in new }
        let factorReceipt: [String: Any] = ["command": "gold_multiplier", "owner": owner,
            "requested": 175, "actual": 175, "status": activeMultiplier]
        try check(multiplier.decode(try bytes(factorReceipt)) != nil,
                  "actual native coin multiplier receipt")
        try check(multiplier.decode(try bytes(factorReceipt.merging(["status": multiplierStatusFields]) { _, new in new })) == nil,
                  "requested factor is not an active actual readback")
        let stale = try JSONDecoder().decode(DemonicMahjongNativeStatus.self,
            from: bytes(multiplierStatusFields.merging(["goldMultiplierOwner": other]) { _, new in new }))
        try check(!multiplier.admits(stale), "different physical owner cannot receive old factor")
        let neutral = String(repeating: "0", count: 32)
        let dormant = activeMultiplier.merging(["goldMultiplierAvailable": false,
              "goldMultiplierActive": NSNull(), "goldMultiplierOwner": NSNull()]) { _, new in new }
        let dormantStatus = try JSONDecoder().decode(DemonicMahjongNativeStatus.self, from: bytes(dormant))
        DemonicMahjongGoldMultiplier.project(&page, status: dormantStatus, writable: true)
        try check(page.controls["coinMultiplier"]?.value == .real(1.75) &&
            page.controls["coinMultiplier"]?.readback?.value == nil &&
            page.controls["coinMultiplier"]?.binding == ["goldMultiplierOwner": .string(neutral)],
            "dormant multiplier intent has a neutral release binding, never actual readback")
        let neutralize = try DemonicMahjongGoldMultiplier.Request([
            "goldMultiplierOwner": .string(neutral), "value": .integer(1)
        ]).mutation()
        let cleared = dormant.merging(["goldMultiplierPoints": 100]) { _, new in new }
        let releaseReceipt: [String: Any] = ["command": "gold_multiplier", "owner": neutral,
            "requested": 100, "actual": 100, "status": cleared]
        try check(neutralize.admits(dormantStatus) && neutralize.decode(try bytes(releaseReceipt)) != nil,
                  "exact neutral release can clear old same-run intent without current map")
        print("demonic_mahjong_map_economy_wire_ok")
        let relics: [String: Any] = ["owner": owner, "version": 2,
            "owned": [100, 100, 101], "eligible": [100,101,102], "canAdd": true]
        let relicNative = native(economy).merging(["mapRelics": relics]) { _, new in new }
        let relicStatus = try JSONDecoder().decode(DemonicMahjongNativeStatus.self, from: bytes(relicNative))
        let relicBinding: BackendFields = ["mapRelicOwner": .string(owner), "mapRelicVersion": .integer(2),
            "mapRelicOwned": .array([.integer(100), .integer(100), .integer(101)])]
        let replaceParams = relicBinding.merging(["operation": .string("replace"),
            "instance": .string("2:1:100"), "replacement": .string("102")]) { _,new in new }
        let replace = try DemonicMahjongMapRelics.Request(replaceParams).mutation()
        try check(replace.admits(relicStatus) &&
                  String(decoding: replace.packet, as: UTF8.self) == "map_relic:\(owner):2:1:100:102:3",
                  "distinct ordered same-catalog relic occurrence")
        let after = relics.merging(["version":3,"owned":[100,101,102]]) { _,new in new }
        let relicReceipt: [String: Any] = ["command":"map_relic","owner":owner,"selection":"2:1:100:102:3",
            "requested":102,"actual":102,"status":relicNative.merging(["mapRelics":after]) { _,new in new }]
        try check(replace.decode(try bytes(relicReceipt)) != nil, "native replace removes exact ordinal and appends")
        for wrong in [[100,102,101],[100,100,102],[100,101,101]] {
            let wrongStatus = after.merging(["owned":wrong]) { _,new in new }
            let wrongReceipt = relicReceipt.merging(["status":relicNative.merging(["mapRelics":wrongStatus]) { _,new in new }]) { _,new in new }
            try check(replace.decode(try bytes(wrongReceipt)) == nil, "wrong order/occurrence isn't exact relic proof")
        }
        let recoveredRelic = try JSONDecoder().decode(DemonicMahjongMapRelics.Request.self, from: replace.proofContext).mutation()
        try check(recoveredRelic.packet == replace.packet && recoveredRelic.decode(try bytes(relicReceipt)) != nil,
                  "retained relic action preserves full exact before-image")
        let names: DemonicMahjongInventory.NameTerms = ["relic100":["en":"A","zh-CN":"甲"],"relic101":["en":"B","zh-CN":"乙"],"relic102":["en":"C","zh-CN":"丙"]]
        DemonicMahjongMapRelics.project(&page,status:relicStatus.mapRelics,writable:true,names:names,
            idTerms:["100":"relic100","101":"relic101","102":"relic102"])
        try check(page.controls["relicInstance"]?.choices?.count == 3 &&
            page.controls["replaceRelic"]?.allowedSubjects?.contains("2:1:100") == true &&
            page.controls["relicReplacement"]?.variants?["2:1:100"]?.choices?.map(\.id) == ["101","102"],
            "real ordered relic selection and filtered replacement alternatives")
        print("demonic_mahjong_gold_multiplier_wire_ok")
        let offerings: [String: Any] = ["owner": owner, "version": 2,
            "owned": [[100,0],[100,1],[101,0]], "removable": [0,1,2], "eligible": [[100,0],[100,1],[100,2],[102,0]], "canAdd": true]
        let offeringNative = native(economy).merging(["mapOfferings": offerings]) { _,new in new }
        let offeringStatus = try JSONDecoder().decode(DemonicMahjongNativeStatus.self, from: bytes(offeringNative))
        let provided = offeringStatus.mapOfferings!.binding
        let missingAuthority = offerings.merging(["removable": [0,2]]) { _,new in new }
        let unavailableOffering = try JSONDecoder().decode(DemonicMahjongNativeStatus.self,
            from: bytes(offeringNative.merging(["mapOfferings":missingAuthority]) { _,new in new }))
        let offeringEdit = try DemonicMahjongMapOfferings.Request(provided.merging([
            "operation":.string("replace"), "instance":.string("2:1:100:1"), "replacement":.string("100:2")
        ]){_,new in new}).mutation()
        try check(offeringEdit.admits(offeringStatus) &&
            String(decoding: offeringEdit.packet, as: UTF8.self) == "map_offering:\(owner):2:1:100:1:100:2:3",
            "exact physical same-catalog offering level and list occurrence")
        try check(!offeringEdit.admits(unavailableOffering), "same saved item without current canonical native display is not removable")
        let offered = offerings.merging(["version":3,"owned":[[100,0],[101,0],[100,2]]]){_,new in new}
        let offeringReceipt:[String:Any] = ["command":"map_offering","owner":owner,"selection":"2:1:100:1:100:2:3",
            "requested":100,"actual":100,"status":offeringNative.merging(["mapOfferings":offered]){_,new in new}]
        try check(offeringEdit.decode(try bytes(offeringReceipt)) != nil,
            "native offering result confirms exact level and physical order")
        let wrongLevel = offered.merging(["owned":[[100,0],[101,0],[100,1]]]){_,new in new}
        let wrongOffering = offeringReceipt.merging(["status":offeringNative.merging(["mapOfferings":wrongLevel]){_,new in new}]){_,new in new}
        try check(offeringEdit.decode(try bytes(wrongOffering)) == nil,
            "same catalog ID is not confirmation of requested offering level")
        let offeringCatalog = try JSONDecoder().decode(DemonicMahjongSavedInventory.Catalog.self, from:
            bytes(["capacity":[:], "offeringLevels":["100":["o0","o1","o2"],"101":["o3"],"102":["o4"]]]))
        let offeringNames:DemonicMahjongInventory.NameTerms = ["o0":["en":"A I","zh-CN":"甲一"],"o1":["en":"A II","zh-CN":"甲二"],
            "o2":["en":"A III","zh-CN":"甲三"],"o3":["en":"B I","zh-CN":"乙一"],"o4":["en":"C I","zh-CN":"丙一"]]
        DemonicMahjongMapOfferings.project(&page,status:offeringStatus.mapOfferings,writable:true,
            names:offeringNames,catalog:offeringCatalog)
        try check(page.controls["offeringInstance"]?.choices?.count == 3 &&
            page.controls["offeringReplacement"]?.variants?["2:1:100:1"]?.choices?.map(\.id) == ["100:0","100:2","102:0"],
            "Core physical offering choices preserve distinct zero-based payload levels")
        print("demonic_mahjong_map_offering_wire_ok")
        // Same saved inventory remains visible. Only exact native removable
        // occurrences can receive a removal or replacement action binding.
        DemonicMahjongMapOfferings.project(&page,status:unavailableOffering.mapOfferings,writable:true,
            names:offeringNames,catalog:offeringCatalog)
        try check(page.controls["offeringInstance"]?.choices?.count == 3 &&
            page.controls["removeOffering"]?.allowedSubjects?.contains("2:1:100:1") == false &&
            page.controls["replaceOffering"]?.allowedSubjects?.contains("2:1:100:1") == false,
            "missing canonical item withholds both mutations without hiding saved inventory")
        let spirits: [String: Any] = ["owner":owner,"version":4,"owned":[100],"ownedTerms":[0],"eligible":[[101,0],[102,1]],"canAdd":true]
        let spiritNative = native(economy).merging(["mapSpirits":spirits]) { _,new in new }
        let spiritStatus = try JSONDecoder().decode(DemonicMahjongNativeStatus.self, from: bytes(spiritNative))
        let spiritEdit = try DemonicMahjongMapSpirits.Request(spiritStatus.mapSpirits!.binding.merging([
            "id":.string("102:1")]) { _,new in new }).mutation()
        try check(spiritEdit.admits(spiritStatus) &&
            String(decoding:spiritEdit.packet,as:UTF8.self)=="map_spirit_acquire:\(owner):4:102:1:1",
            "native Figurine catalog choice retains actual term and before-list")
        let spiritAfter = spirits.merging(["version":5,"owned":[100,102],"ownedTerms":[0,1]]) { _,new in new }
        let spiritReceipt: [String: Any] = ["command":"map_spirit_acquire","owner":owner,"selection":"4:102:1:1",
            "requested":102,"actual":102,"status":spiritNative.merging(["mapSpirits":spiritAfter]) { _,new in new }]
        try check(spiritEdit.decode(try bytes(spiritReceipt)) != nil,"exact native ordered acquisition")
        let wrongSpirit = spiritAfter.merging(["owned":[102,100],"ownedTerms":[1,0]]) { _,new in new }
        try check(spiritEdit.decode(try bytes(spiritReceipt.merging(["status":spiritNative.merging(["mapSpirits":wrongSpirit]){_,new in new}]){_,new in new})) == nil,"reordered physical stock does not confirm acquisition")
        let recoveredSpirit = try JSONDecoder().decode(DemonicMahjongMapSpirits.Request.self,from:spiritEdit.proofContext).mutation()
        try check(recoveredSpirit.packet==spiritEdit.packet && recoveredSpirit.decode(try bytes(spiritReceipt)) != nil,"retained Figurine acquisition proof")
        DemonicMahjongMapSpirits.project(&page,status:spiritStatus.mapSpirits,writable:true,names:[
            "LingYong/Individual/A/Name":["en":"A","zh-CN":"甲"],"LingYong/Individual/B/Name":["en":"B","zh-CN":"乙"]])
        try check(page.controls["acquireSpiritChoice"]?.choices?.map(\.id)==["101:0","102:1"] &&
            page.controls["acquireSpiritChoice"]?.selectionOwner==spiritStatus.mapSpirits!.binding,
            "exact bilingual available acquisition choices preserve same owner")
        let fullSpirits = spirits.merging(["version":8,"owned":[100,101],"ownedTerms":[0,1],
            "eligible":[[102,2]],"canAdd":false,"canReplace":true]) { _,new in new }
        let fullNative = spiritNative.merging(["mapSpirits":fullSpirits]) { _,new in new }
        let fullStatus = try JSONDecoder().decode(DemonicMahjongNativeStatus.self,from:bytes(fullNative))
        let replaceSpirit = try DemonicMahjongMapSpirits.ReplaceRequest(fullStatus.mapSpirits!.binding.merging([
            "instance":.string("8:0:100"),"replacement":.string("102:2")]) { _,new in new }).mutation()
        try check(replaceSpirit.admits(fullStatus) && replaceSpirit.packetTimeout==8 &&
            String(decoding:replaceSpirit.packet,as:UTF8.self)=="map_spirit_replace:\(owner):8:0:100:102:2:2",
            "actual async native replacement has independent completion budget and works at full capacity")
        let replacedSpirits = fullSpirits.merging(["version":9,"owned":[101,102],"ownedTerms":[1,2]]) { _,new in new }
        let replacedReceipt:[String:Any] = ["command":"map_spirit_replace","owner":owner,"selection":"8:0:100:102:2:2",
            "requested":102,"actual":102,"status":fullNative.merging(["mapSpirits":replacedSpirits]){_,new in new}]
        try check(replaceSpirit.decode(try bytes(replacedReceipt)) != nil,"exact async terminal ordered removal then native add")
        let uncompletedSpirit = replacedReceipt.merging(["actual":NSNull(),"status":fullNative]) { _,new in new }
        try check(replaceSpirit.decode(try bytes(uncompletedSpirit)) == nil,"started native replacement is not a terminal receipt")
        let wrongReplaced = replacedSpirits.merging(["owned":[102,101],"ownedTerms":[2,1]]) { _,new in new }
        try check(replaceSpirit.decode(try bytes(replacedReceipt.merging(["status":fullNative.merging(["mapSpirits":wrongReplaced]){_,new in new}]){_,new in new})) == nil,"wrong physical order is not replacement proof")
        let recoveredReplacement = try JSONDecoder().decode(DemonicMahjongMapSpirits.ReplaceRequest.self,from:replaceSpirit.proofContext).mutation()
        try check(recoveredReplacement.packet==replaceSpirit.packet && recoveredReplacement.decode(try bytes(replacedReceipt)) != nil,"retained native async terminal proof")
        DemonicMahjongMapSpirits.project(&page,status:fullStatus.mapSpirits,writable:true,names:[
            "LingYong/Individual/A/Name":["en":"A","zh-CN":"甲"],"LingYong/Individual/B/Name":["en":"B","zh-CN":"乙"],
            "LingYong/Individual/C/Name":["en":"C","zh-CN":"丙"]])
        try check(page.controls["spiritInstance"]?.choices?.map(\.id)==["8:0:100","8:1:101"] &&
            page.controls["replaceSpirit"]?.allowedSubjects?.contains("8:0:100") == true &&
            page.controls["spiritReplacement"]?.variants?["8:0:100"]?.choices?.map(\.id)==["102:2"],
            "same Core generic spirit card displays actual ordered map subjects and eligible catalog")
        let removeSpirit = try DemonicMahjongMapSpirits.ReplaceRequest(fullStatus.mapSpirits!.binding.merging([
            "instance":.string("8:0:100")]) { _,new in new }).mutation()
        try check(removeSpirit.admits(fullStatus) && removeSpirit.method=="map_spirit_remove" &&
            String(decoding:removeSpirit.packet,as:UTF8.self)=="map_spirit_replace:\(owner):8:0:100:0:-1:2",
            "same native removal terminal has distinct internal action/receipt context")
        let removedSpirits = fullSpirits.merging(["version":9,"owned":[101],"ownedTerms":[1]]){_,new in new}
        let removedReceipt:[String:Any] = ["command":"map_spirit_replace","owner":owner,"selection":"8:0:100:0:-1:2",
            "requested":0,"actual":0,"status":fullNative.merging(["mapSpirits":removedSpirits]){_,new in new}]
        try check(removeSpirit.decode(try bytes(removedReceipt)) != nil && removeSpirit.decode(try bytes(replacedReceipt)) == nil,
            "pure map removal requires exact remaining list, not another item acquisition")
        // Unified two-card Inventory workbench (Acquire + Manage Held Items).
        var unified = WorkbenchState(connected: true, controls: [:])
        let spiritNames: DemonicMahjongInventory.NameTerms = [
            "LingYong/Individual/A/Name": ["en": "A", "zh-CN": "甲"],
            "LingYong/Individual/B/Name": ["en": "B", "zh-CN": "乙"],
            "LingYong/Individual/C/Name": ["en": "C", "zh-CN": "丙"],
            "relic100": ["en": "Relic A", "zh-CN": "遗物甲"],
            "relic101": ["en": "Relic B", "zh-CN": "遗物乙"],
            "relic102": ["en": "Relic C", "zh-CN": "遗物丙"],
            "o0": ["en": "Tribute I", "zh-CN": "祭品一"],
            "o1": ["en": "Tribute II", "zh-CN": "祭品二"],
            "o2": ["en": "Tribute III", "zh-CN": "祭品三"],
            "o3": ["en": "Tribute B", "zh-CN": "祭品乙"],
            "o4": ["en": "Tribute C", "zh-CN": "祭品丙"],
        ]
        DemonicMahjongInventoryWorkbench.project(&unified, inventory: nil, spiritProgress: nil,
            mapSpirits: fullStatus.mapSpirits, mapRelics: relicStatus.mapRelics, mapOfferings: offeringStatus.mapOfferings,
            writable: true, names: spiritNames,
            relicTerms: ["100": "relic100", "101": "relic101", "102": "relic102"],
            offeringCatalog: offeringCatalog)
        try check(unified.controls["acquireItemCategory"]?.choices?.count == 3 &&
                  unified.controls["acquireInventoryItem"]?.subjectActions?["spirit:102:2"]?.issue?.key == "demonicMahjong.issue.slotsFull" &&
                  unified.controls["acquireInventoryItem"]?.allowedSubjects?.contains("relic:102") == true &&
                  unified.controls["ownedItem"]?.choices?.count == 8 &&
                  unified.controls["spiritGrowthInput"]?.variants?["spirit:8:0:100"]?.omitted == true &&
                  unified.controls["spiritChargeInput"]?.variants?["relic:2:0:100"]?.omitted == true,
                  "unified inventory editor routes per-category availability and omits inapplicable progress inputs")
        let acquireRelicBinding = unified.controls["acquireInventoryItem"]!.binding!
        let routedAcquire = try DemonicMahjongInventoryWorkbench.acquireMutation(acquireRelicBinding.merging([
            "category": .string("relic"), "id": .string("relic:102")
        ]) { _, new in new })
        try check(routedAcquire.method == "map_relic" && routedAcquire.admits(relicStatus),
                  "unified acquire routes strictly to exact map_relic mutation")
        let replaceBinding = unified.controls["replaceInventoryItem"]!.binding!
        let routedReplace = try DemonicMahjongInventoryWorkbench.replaceMutation(replaceBinding.merging([
            "instance": .string("spirit:8:0:100"), "replacement": .string("spirit:102:2")
        ]) { _, new in new })
        try check(routedReplace.method == "map_spirit_replace" && routedReplace.admits(fullStatus),
                  "unified replace routes strictly to exact map_spirit_replace mutation")
        let removeBinding = unified.controls["removeInventoryItem"]!.binding!
        let routedRemove = try DemonicMahjongInventoryWorkbench.removeMutation(removeBinding.merging([
            "instance": .string("offering:2:1:100:1")
        ]) { _, new in new })
        try check(routedRemove.method == "map_offering" && routedRemove.admits(offeringStatus),
                  "unified remove routes strictly to exact map_offering removal")
        var offlineUnified = WorkbenchState(connected: false, controls: [:])
        DemonicMahjongInventoryWorkbench.project(&offlineUnified, inventory: nil, spiritProgress: nil,
            mapSpirits: nil, mapRelics: nil, mapOfferings: nil, writable: false, names: spiritNames,
            relicTerms: ["100": "relic100"], offeringCatalog: offeringCatalog)
        try check(offlineUnified.controls["acquireItemChoice"]?.variants?["spirit"]?.choices?.allSatisfy({ $0.browsable == true && $0.enabled == false }) == true &&
                  offlineUnified.controls["ownedItem"]?.choices?.isEmpty == true &&
                  offlineUnified.controls["acquireInventoryItem"]?.binding == nil,
                  "detached unified inventory exposes browsable catalog only without authority")
        print("demonic_mahjong_map_spirit_wire_ok")
        print("demonic_mahjong_map_relic_wire_ok")
    }
}
