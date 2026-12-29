import Foundation

enum MatchWireFixture {
    private struct Failure: Error { let message: String }
    private static func check(_ condition: Bool, _ description: String) throws {
        guard condition else { throw Failure(message: description) }
    }

    static func run() throws {
        let owner = "0123456789abcdef0123456789abcdef"
        let drawOwner = "fedcba9876543210fedcba9876543210"
        let replacement = "00112233445566778899aabbccddeeff"
        let winOwner = "aabbccddeeff0123456789abcdef0123"
        let healthOwner = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        let soulOwner = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
        func data(_ value: [String: Any]) throws -> Data {
            try JSONSerialization.data(withJSONObject: value)
        }
        func native(_ match: [String: Any]) -> [String: Any] {
            ["command": "status", "runtimeReady": true, "managerObservation": "present",
             "managerInstance": 2, "globalObservation": "absent", "saveObservation": "absent",
             "hasSaver": false, "currencyWritable": false, "match": match]
        }
        let match: [String: Any] = [
            "ownerObservation": "present", "sceneInstance": -20, "roundEnded": false,
            "playerInstance": -30, "statisticsInstance": -40, "scoreboardInstance": -50,
            "drawsLeft": 8, "drawsTotal": 20, "drawOwner": drawOwner,
            "winOwner": winOwner, "winSlots": 6, "winsRemaining": 4, "huSlotCursor": 2,
            "healthOwner": healthOwner, "soulOwner": soulOwner, "health": 3, "maxHealth": 6,
            "soul": 14, "maxSoul": 15,
            "scoreOwner": owner, "playerScore": "123456789012345.00", "opponentScore": "42",
            "statisticsPlayerScore": "0", "statisticsOpponentScore": "0",
        ]
        let nativeStatus = try JSONDecoder().decode(DemonicMahjongNativeStatus.self, from: data(native(match)))
        try check(nativeStatus.consistent, "complete active match")
        let params: BackendFields = ["side": .string("player"), "scoreOwner": .string(owner),
                                     "value": .integer(123456789012345)]
        let score = try DemonicMahjongMatch.ScoreRequest(params).mutation()
        try check(String(decoding: score.packet, as: UTF8.self) == "match_score:\(owner):player:123456789012345",
            "exact score wire target")
        try check(score.admits(nativeStatus), "exact current score owner")
        for fields: BackendFields in [
            ["side": .string("ai")], ["scoreOwner": .string(owner.uppercased())],
            ["value": .integer(1_000_000_000_000_001)], ["value": .real(1.5)],
            ["value": .bool(true)], ["extra": .bool(true)]
        ] {
            let invalid = params.merging(fields) { _, new in new }
            var rejected = false
            do { _ = try DemonicMahjongMatch.ScoreRequest(invalid) } catch { rejected = true }
            try check(rejected, "reject inadmissible score request")
        }

        let receipt: [String: Any] = ["command": "match_score", "side": "player", "owner": owner,
            "requested": 123456789012345, "actual": "123456789012345", "status": native(match)]
        try check(score.decode(try data(receipt)) != nil, "whole Decimal score actually confirmed")
        for patch: [String: Any] in [
            ["command": "status"], ["side": "opponent"], ["owner": replacement],
            ["requested": 999], ["actual": "123456789012345.1"], ["actual": NSNull()],
            ["status": native(match.merging(["scoreOwner": replacement]) { _, new in new })],
            ["status": native(match.merging(["playerScore": "42"]) { _, new in new })]
        ] {
            try check(score.decode(try data(receipt.merging(patch) { _, new in new })) == nil,
                "reject another or unconfirmed score receipt")
        }
        let recovered = try DemonicMahjongMatch.recover(method: score.method, proofContext: score.proofContext)
        try check(recovered?.packet == score.packet && recovered?.decode(try data(receipt)) != nil,
            "lost score outcome uses original durable identity and exact receipt")

        let draw = try DemonicMahjongMatch.DrawRequest(["drawOwner": .string(drawOwner), "value": .integer(8)]).mutation()
        let drawReceipt: [String: Any] = ["command": "match_draws_left", "owner": drawOwner,
            "requested": 8, "actual": 8, "status": native(match)]
        try check(draw.admits(nativeStatus), "current draw owner admitted")
        try check(draw.decode(try data(drawReceipt)) != nil, "confirmed draw receipt")
        try check(draw.decode(try data(drawReceipt.merging(["status": native(match.merging(["drawsLeft": 7]) { _, new in new })]) { _, new in new })) == nil,
            "requested draw count is not an actual readback")

        let win = try DemonicMahjongMatch.WinRequest(["winOwner": .string(winOwner), "value": .integer(6)]).mutation()
        let winReceipt: [String: Any] = ["command": "match_win_slots", "owner": winOwner,
            "requested": 6, "actual": 6, "status": native(match)]
        try check(win.admits(nativeStatus) && win.decode(try data(winReceipt)) != nil,
            "exact Hu slot capacity receipt")
        let usedRequest = try DemonicMahjongMatch.WinRequest(["winOwner": .string(winOwner), "value": .integer(1)]).mutation()
        try check(!usedRequest.admits(nativeStatus), "must never remove consumed slots")
        let invalidWin = try JSONDecoder().decode(DemonicMahjongNativeStatus.self,
            from: data(native(match.merging(["winsRemaining": 5]) { _, new in new })))
        try check(invalidWin.match?.consistent == false, "remaining Hu slots are physical count minus cursor")

        let hp = try DemonicMahjongMatch.VitalRequest(["vital": .string("health"), "vitalOwner": .string(healthOwner), "value": .integer(3)]).mutation()
        let hpReceipt: [String: Any] = ["command":"match_vital", "vital":"health", "owner":healthOwner,
            "requested":3, "actual":3, "status":native(match)]
        try check(hp.admits(nativeStatus) && hp.decode(try data(hpReceipt)) != nil, "exact health authority")
        let excessive = try DemonicMahjongMatch.VitalRequest(["vital": .string("soul"), "vitalOwner": .string(soulOwner), "value": .integer(16)]).mutation()
        try check(!excessive.admits(nativeStatus), "cannot set current Soul above effective cap")
        var rejectedCap = false
        do { _ = try DemonicMahjongMatch.VitalRequest(["vital": .string("maxHealth"), "vitalOwner": .string(healthOwner), "value": .integer(100)]) }
        catch { rejectedCap = true }
        try check(rejectedCap, "physical HP display edit range")
        let maxSoul = try DemonicMahjongMatch.VitalRequest(["vital": .string("maxSoul"), "vitalOwner": .string(soulOwner), "value": .integer(15)]).mutation()
        let maxReceipt: [String: Any] = ["command":"match_vital","vital":"maxSoul","owner":soulOwner,
            "requested":15,"actual":15,"status":native(match)]
        try check(maxSoul.decode(try data(maxReceipt)) != nil, "effective game Soul cap is exact readback")
        try check(maxSoul.decode(try data(maxReceipt.merging(["status":native(match.merging(["maxSoul":10]) { _,new in new })]) { _,new in new })) == nil,
            "requested cap without actual queued native state is not completion")

        var page = WorkbenchState(connected: true, controls: [:])
        DemonicMahjongMatch.project(&page, status: nativeStatus.match, writable: true)
        try check(page.controls["playerScore"]?.value == .integer(123456789012345) &&
            page.controls["opponentScore"]?.value == .integer(42) &&
            page.controls["drawsRemaining"]?.value == .integer(8) &&
            page.controls["winSlots"]?.value == .integer(6) && page.controls["winSlots"]?.minimum == .integer(2) &&
            page.controls["winSlots"]?.detail?.arguments == ["4"] &&
            page.controls["health"]?.value == .integer(3) && page.controls["health"]?.maximum == .integer(6) &&
            page.controls["soul"]?.value == .integer(14) && page.controls["soul"]?.maximum == .integer(15),
            "all independent native readings")
        try check(page.controls["playerScore"]?.binding == ["scoreOwner": .string(owner)] &&
            page.controls["drawsRemaining"]?.binding == ["drawOwner": .string(drawOwner)], "separate exact owners")
        let fractional = try JSONDecoder().decode(DemonicMahjongNativeStatus.self,
            from: data(native(match.merging(["playerScore": "79228162514264337593543950335"]) { _, new in new })))
        DemonicMahjongMatch.project(&page, status: fractional.match, writable: true)
        try check(page.controls["playerScore"]?.value == nil &&
            page.controls["playerScore"]?.detail?.arguments == ["79228162514264337593543950335"] &&
            page.controls["playerScore"]?.binding == nil, "wide exact score is not rounded or write-authorized")
        page.connected = false
        DemonicMahjongMatch.project(&page, status: nativeStatus.match, writable: true)
        try check(page.controls["playerScore"]?.value == nil && page.controls["drawsRemaining"]?.binding == nil,
            "disconnect retires score and draw owner")
        print("demonic_mahjong_match_wire_ok")
    }
}
