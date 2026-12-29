import Foundation

enum InventoryWireFixture {
    static func run() throws {
        let source = #"{"ownerObservation":"present","sceneInstance":-42,"playerInstance":-22,"spiritContainerInstance":-12,"relicContainerInstance":-13,"offeringContainerInstance":-14,"spiritSlots":4,"savedSpiritSlots":4,"offeringSlots":3,"spiritStorageSlots":1,"spiritOwner":"0123456789abcdef0123456789abcdef","spiritCount":2,"relicCount":1,"offeringCount":1,"spiritItems":{"version":-7,"items":[{"instance":-31,"id":100,"level":2,"nameTerm":"LingYong/Individual/100_asset1/Name"},{"instance":-32,"id":100,"level":1,"nameTerm":"LingYong/Individual/100_asset2/Name"}]},"relicItems":{"version":0,"items":[{"instance":-33,"id":99,"nameTerm":"Relic/Individual/99_asset/Name"}]},"offeringItems":{"version":1,"items":[{"instance":-34,"id":98,"level":2,"nameTerm":"Offering/Individual/98_asset/Name"}]}}"#
        func status(_ value: String) throws -> DemonicMahjongInventory.Status {
            try JSONDecoder().decode(DemonicMahjongInventory.Status.self, from: Data(value.utf8))
        }
        let result = try status(source)
        try ProgressionWireFixture.check(result.consistent, "same catalog distinct physical item identities")
        for (old, new) in [
            (#""instance":-32"#, #""instance":-31"#),
            (#""spiritCount":2"#, #""spiritCount":1"#),
            (#""spiritContainerInstance":-12"#, #""spiritContainerInstance":null"#),
            (#""sceneInstance":-42"#, #""sceneInstance":null"#),
            (#""playerInstance":-22"#, #""playerInstance":null"#)
        ] {
            let invalid = try status(source.replacingOccurrences(of: old, with: new))
            try ProgressionWireFixture.check(!invalid.consistent, "invalid inventory owner/list rejected")
        }
        let owner = "0123456789abcdef0123456789abcdef"
        let request = try DemonicMahjongInventory.RemoveSpiritRequest(["instance": .string(owner + ":-7:-31:100:2"), "spiritOwner": .string(owner)])
        try ProgressionWireFixture.check(request.admits(result) && request.packet == "remove_spirit:" + owner + ":-7:-31:100:2",
            "exact selected physical item")
        let invalidTarget = try DemonicMahjongInventory.RemoveSpiritRequest(["instance": .string(owner + ":-6:-31:100:2"), "spiritOwner": .string(owner)])
        try ProgressionWireFixture.check(!invalidTarget.admits(result), "stale list version refused")
        let after = try status(source.replacingOccurrences(of: #""spiritCount":2"#, with: #""spiritCount":1"#)
            .replacingOccurrences(of: #""version":-7"#, with: #""version":-6"#)
            .replacingOccurrences(of: #"{"instance":-31,"id":100,"level":2,"nameTerm":"LingYong/Individual/100_asset1/Name"},"#, with: ""))
        try ProgressionWireFixture.check(request.confirms(command: "remove_spirit", echoedOwner: owner,
            echoedSelection: request.selection, requested: -31, actual: -31, status: after), "correct same-owner physical deletion")
        try ProgressionWireFixture.check(!request.confirms(command: "remove_spirit", echoedOwner: owner,
            echoedSelection: request.selection, requested: -31, actual: -32, status: after), "incorrect object receipt rejected")
        let missingRows = try status(source.replacingOccurrences(of: #""spiritCount":2"#, with: #""spiritCount":1"#)
            .replacingOccurrences(of: #"{"version":-7,"items":[{"instance":-31,"id":100,"level":2,"nameTerm":"LingYong/Individual/100_asset1/Name"},{"instance":-32,"id":100,"level":1,"nameTerm":"LingYong/Individual/100_asset2/Name"}]}"#, with: "null"))
        try ProgressionWireFixture.check(missingRows.spiritItems == nil &&
            !request.confirms(command: "remove_spirit", echoedOwner: owner,
            echoedSelection: request.selection, requested: -31, actual: -31, status: missingRows),
            "count-only removal receipt cannot confirm the selected physical item")
        var page = WorkbenchState(connected: true, controls: [:])
        DemonicMahjongInventory.project(&page, status: result)
        try ProgressionWireFixture.check(page.controls["spiritSlots"]?.value == .integer(4) &&
            page.controls["offeringSlots"]?.value == .integer(3) && page.controls["spiritStorageSlots"]?.value == .integer(1),
            "actual three native capacity readings")
        for id in ["spiritSlots", "offeringSlots", "spiritStorageSlots"] {
            try ProgressionWireFixture.check(page.controls[id]?.issue != nil && page.controls[id]?.binding == nil,
                "observation gives no mutation authority")
        }
        let names: DemonicMahjongInventory.NameTerms = [
            "LingYong/Individual/100_asset1/Name": ["en": "Example A lv.2", "zh-CN": "示例甲 lv.2"],
            "LingYong/Individual/100_asset2/Name": ["en": "Example A lv.1", "zh-CN": "示例甲 lv.1"],
            "Relic/Individual/99_asset/Name": ["en": "Example Relic", "zh-CN": "示例遗物"],
            "Offering/Individual/98_asset/Name": ["en": "Example Tribute", "zh-CN": "示例祭品"],
        ]
        DemonicMahjongInventory.project(&page, status: result, writable: true, names: names)
        try ProgressionWireFixture.check(page.controls["spiritInstance"]?.choices?.count == 2 &&
            page.controls["removeSpirit"]?.binding == ["spiritOwner": .string(owner)] &&
            page.controls["removeSpirit"]?.allowedSubjects?.contains(request.selectionToken) == true,
            "Core generic picker binds exact named physical subjects")
        try ProgressionWireFixture.check(page.controls["relicInstance"]?.selected == .string("-33") &&
            page.controls["offeringInstance"]?.selected == .string("-34") &&
            page.controls["removeRelic"]?.binding == nil && page.controls["removeOffering"]?.binding == nil,
            "other actual inventory is read-only without a native mutation grant")
        DemonicMahjongInventory.project(&page, status: result, writable: true, names: [:])
        try ProgressionWireFixture.check(page.controls["removeSpirit"]?.issue != nil &&
            page.controls["removeSpirit"]?.binding == nil,
            "no fabricated label becomes an available action")
        page.connected = false
        DemonicMahjongInventory.project(&page, status: result)
        try ProgressionWireFixture.check(page.controls["spiritSlots"]?.value == nil &&
            page.controls["offeringSlots"]?.value == nil && page.controls["spiritStorageSlots"]?.value == nil,
            "detached capacity observation withdrawn")
        let progressInventory = try status(source.replacingOccurrences(of: #""id":100,"level":2"#, with: #""id":112,"level":2"#)
            .replacingOccurrences(of: #""id":100,"level":1"#, with: #""id":259,"level":1"#))
        func progress(_ raw: String) throws -> DemonicMahjongSpiritProgress.Status {
            try JSONDecoder().decode(DemonicMahjongSpiritProgress.Status.self, from: Data(raw.utf8))
        }
        let progressJSON = #"{"owner":"0123456789abcdef0123456789abcdef","version":-7,"rows":[{"instance":-31,"id":112,"growthBits":1092616192},{"instance":-32,"id":259,"charge":1,"maximum":3}]}"#
        let beforeProgress = try progress(progressJSON)
        try ProgressionWireFixture.check(beforeProgress.consistent(inventory: progressInventory) && !beforeProgress.consistent(inventory: result),
            "exact supported native class and physical inventory rows")
        let growthToken = owner + ":-7:-31:112:2", chargeToken = owner + ":-7:-32:259:2"
        let growth = try DemonicMahjongSpiritProgress.Request(kind: .growth, params: ["instance": .string(growthToken),
            "spiritOwner": .string(owner), "value": .real(20)])
        let charge = try DemonicMahjongSpiritProgress.Request(kind: .charge, params: ["instance": .string(chargeToken),
            "spiritOwner": .string(owner), "value": .integer(3)])
        try ProgressionWireFixture.check(growth.packet == "spirit_progress:" + growthToken + ":0:1101004800" &&
            growth.admits(inventory: progressInventory, status: beforeProgress) &&
            charge.admits(inventory: progressInventory, status: beforeProgress), "actual Single bits and exact charge count")
        let invalidCharge = try DemonicMahjongSpiritProgress.Request(kind: .charge, params: ["instance": .string(chargeToken),
            "spiritOwner": .string(owner), "value": .integer(4)])
        try ProgressionWireFixture.check(!invalidCharge.admits(inventory: progressInventory, status: beforeProgress), "native hatch threshold cap")
        let afterProgress = try progress(progressJSON.replacingOccurrences(of: "1092616192", with: "1101004800")
            .replacingOccurrences(of: #""charge":1"#, with: #""charge":3"#))
        try ProgressionWireFixture.check(growth.confirms(command: "spirit_growth", owner: owner, selection: growth.physical.selection,
            requested: growth.target, actual: growth.target, inventory: progressInventory, status: afterProgress), "actual native growth bits confirm")
        try ProgressionWireFixture.check(!growth.confirms(command: "spirit_growth", owner: owner, selection: growth.physical.selection,
            requested: growth.target, actual: growth.target, inventory: progressInventory, status: beforeProgress), "unchanged native growth cannot confirm")
        var progressPage = WorkbenchState(connected: true, controls: ["spiritInstance": .init(choices: [
            .init(id: growthToken, names: ["en": "PiXiu", "zh-CN": "貔貅"]),
            .init(id: chargeToken, names: ["en": "Egg", "zh-CN": "蛋"])])])
        DemonicMahjongSpiritProgress.project(&progressPage, inventory: progressInventory, status: beforeProgress, writable: true)
        try ProgressionWireFixture.check(progressPage.controls["setSpiritGrowth"]?.allowedSubjects == [growthToken] &&
            progressPage.controls["setSpiritCharge"]?.allowedSubjects == [chargeToken] &&
            progressPage.controls["spiritGrowthInput"]?.variants?[growthToken]?.value == .real(10) &&
            progressPage.controls["spiritChargeInput"]?.variants?[chargeToken]?.ceiling == .integer(3),
            "only exact current subject exposes each independently proved field")
        progressPage.connected = false
        DemonicMahjongSpiritProgress.project(&progressPage, inventory: progressInventory, status: beforeProgress, writable: true)
        try ProgressionWireFixture.check(progressPage.controls["setSpiritGrowth"]?.binding == nil, "detach retires progress authority")
        print("demonic_mahjong_inventory_wire_ok")
    }
}
