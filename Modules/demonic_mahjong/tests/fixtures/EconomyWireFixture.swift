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
        var page = WorkbenchState(connected: true, controls: ["offeringSlots": .init(value: .integer(3), issue: .init("demonicMahjong.issue.planned"))])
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
        print("demonic_mahjong_map_economy_wire_ok")
    }
}
