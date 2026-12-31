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
            "ownerObservation": "present", "sceneInstance": -20, "roundEnded": false, "canForceWin": true,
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

        let force = try DemonicMahjongMatch.ForceWinRequest(["scoreOwner": .string(owner), "sceneInstance": .integer(-20)]).mutation()
        let ended = match.merging(["scoreOwner": NSNull(), "drawOwner": NSNull(), "winOwner": NSNull(),
            "healthOwner": NSNull(), "soulOwner": NSNull(), "roundEnded": true, "canForceWin": false,
            "playerScore": "1", "opponentScore": "0"]) { _, new in new }
        let forceReceipt: [String: Any] = ["command":"match_force_win", "owner":owner, "requested":1,
            "actual":1, "status":native(ended)]
        try check(force.admits(nativeStatus) && force.decode(try data(forceReceipt)) != nil,
            "exact normal winning settlement initiated on same scene")
        let repeated = try JSONDecoder().decode(DemonicMahjongNativeStatus.self, from:data(native(ended)))
        try check(!force.admits(repeated), "ended scene cannot accept a second win")
        for changed: [String: Any] in [["sceneInstance": -21], ["roundEnded": false], ["playerScore": "0"], ["opponentScore": "2"]] {
            let receipt = forceReceipt.merging(["status": native(ended.merging(changed) { _,new in new })]) { _,new in new }
            try check(force.decode(try data(receipt)) == nil, "reject false or wrong-scene winning settlement receipt")
        }

        let mapToken = "abababababababababababababababab"
        let mapValues:[String:Any] = ["health":4,"maxHealth":8,"healthOwner":mapToken,
            "soul":10,"maxSoul":15,"soulOwner":soulOwner]
        let mapNative = native(match).merging(["match":NSNull(),"mapVitals":mapValues]){_,new in new}
        let mapStatus = try JSONDecoder().decode(DemonicMahjongNativeStatus.self,from:data(mapNative))
        let mapVital = try DemonicMahjongMatch.VitalRequest(["vital":.string("health"),
            "vitalOwner":.string(mapToken),"value":.integer(4)]).mutation()
        try check(mapVital.admits(mapStatus),"exact map HP authority")
        let mapReceipt:[String:Any] = ["command":"match_vital","owner":mapToken,"vital":"health",
            "requested":4,"actual":4,"status":mapNative]
        try check(mapVital.decode(try data(mapReceipt)) != nil,"actual map health mirror receipt")
        let both = try JSONDecoder().decode(DemonicMahjongNativeStatus.self,
            from:data(native(match).merging(["mapVitals":mapValues]){_,new in new}))
        try check(!mapVital.admits(both),"old map token cannot retarget active match")
        var mapPage=WorkbenchState(connected:true,controls:[:])
        DemonicMahjongMatch.project(&mapPage,status:mapStatus.match,mapVitals:mapStatus.mapVitals,writable:true)
        try check(mapPage.controls["health"]?.binding == ["vitalOwner":.string(mapToken)] &&
            mapPage.controls["health"]?.value == .integer(4),"map resource uses exact displayed owner and value")

        let initialGuards: [String: Any] = ["healthGuardAvailable": true, "healthGuardEnabled": false, "healthGuard": false, "healthGuardOwner":healthOwner,
            "soulGuardAvailable": true, "soulGuardEnabled": false, "soulGuard": false, "soulGuardOwner":soulOwner]
        let healthGuard = try DemonicMahjongGuards.Request(["vital": .string("health"), "guardOwner": .string(healthOwner), "enabled": .bool(true)]).mutation()
        let guarded = native(match).merging(initialGuards) { _, new in new }
        let guardStatus = try JSONDecoder().decode(DemonicMahjongNativeStatus.self, from:data(guarded))
        try check(healthGuard.admits(guardStatus), "guard enable uses the exact active health owner")
        let enabled = guarded.merging(["healthGuardEnabled": true, "healthGuard": true]) { _, new in new }
        let enabledReceipt: [String: Any] = ["command":"match_guard","owner":healthOwner,"vital":"health",
            "requested":1,"actual":1,"status":enabled]
        try check(healthGuard.decode(try data(enabledReceipt)) != nil, "actual native health guard enabled")
        try check(healthGuard.decode(try data(enabledReceipt.merging(["status":guarded]) { _,new in new })) == nil,
            "stored request does not masquerade as active guard")
        let neutral = String(repeating:"0",count:32)
        var rejectedNeutral = false
        do { _ = try DemonicMahjongGuards.Request(["vital":.string("health"),"guardOwner":.string(neutral),"enabled":.bool(true)]) }
        catch { rejectedNeutral = true }
        try check(rejectedNeutral, "neutral release token is never activation authority")
        let dormantGuard = enabled.merging(["match":NSNull(), "healthGuardAvailable":false, "healthGuard":NSNull(), "healthGuardOwner":NSNull()]) { _,new in new }
        let dormantStatus = try JSONDecoder().decode(DemonicMahjongNativeStatus.self, from:data(dormantGuard))
        var dormantPage=WorkbenchState(connected:true,controls:[:])
        DemonicMahjongGuards.project(&dormantPage,status:dormantStatus,writable:true)
        try check(dormantPage.controls["infiniteHealth"]?.value == .bool(true) &&
            dormantPage.controls["infiniteHealth"]?.active == nil && dormantPage.controls["infiniteHealth"]?.issue == nil &&
            dormantPage.controls["infiniteHealth"]?.binding == ["guardOwner":.string(neutral)],
            "dormant guard remains releasable without claiming actual effect")
        let release = try DemonicMahjongGuards.Request(["vital":.string("health"),"guardOwner":.string(neutral),"enabled":.bool(false)]).mutation()
        let disabled = dormantGuard.merging(["healthGuardEnabled":false]) { _,new in new }
        let offReceipt: [String: Any] = ["command":"match_guard","owner":neutral,"vital":"health",
            "requested":0,"actual":0,"status":disabled]
        try check(release.admits(dormantStatus)&&release.decode(try data(offReceipt)) != nil,
            "individual no-scene guard release has exact OFF receipt")

        let initialScoreEffects: [String: Any] = ["scoreEffectOwner":owner, "finalScoreAvailable":true,
            "finalScorePoints":100, "finalScoreActive":false, "opponentScoreGuardAvailable":true,
            "opponentScoreGuardEnabled":false, "opponentScoreGuard":false,
            "baseScoreAvailable":true,"baseScoreTarget":NSNull(),"baseScoreActive":false,
            "fanCountAvailable":true,"fanCountTarget":NSNull(),"fanCountActive":false,
            "ordinaryScoreAvailable":true,"ordinaryScorePoints":100,"ordinaryScoreActive":false,
            "independentScoreAvailable":true,"independentScorePoints":100,"independentScoreActive":false]
        let effectStatus = native(match).merging(initialScoreEffects) { _, new in new }
        let finalFactor = try DemonicMahjongScoreEffects.Request(["effect":.string("final"),
            "scoreEffectOwner":.string(owner),"value":.real(1.75)]).mutation()
        try check(String(decoding:finalFactor.packet,as:UTF8.self) == "score_effect:\(owner):final:175",
            "exact hundredth-factor wire")
        let finalApplied = effectStatus.merging(["finalScorePoints":175,"finalScoreActive":true]){_,new in new}
        let finalReceipt:[String:Any] = ["command":"score_effect","owner":owner,"effect":"final",
            "requested":175,"actual":175,"status":finalApplied]
        try check(finalFactor.decode(try data(finalReceipt)) != nil, "final score coefficient exact active confirmation")
        let wrongEffect = finalApplied.merging(["finalScoreActive":NSNull()]){_,new in new}
        try check(finalFactor.decode(try data(finalReceipt.merging(["status":wrongEffect]){_,new in new})) == nil,
            "configured score factor is not active proof")
        let suppress = try DemonicMahjongScoreEffects.Request(["effect":.string("opponent"),
            "scoreEffectOwner":.string(owner),"enabled":.bool(true)]).mutation()
        let suppressApplied = effectStatus.merging(["opponentScoreGuardEnabled":true,"opponentScoreGuard":true]){_,new in new}
        let suppressReceipt:[String:Any] = ["command":"score_effect","owner":owner,"effect":"opponent",
            "requested":1,"actual":1,"status":suppressApplied]
        try check(suppress.decode(try data(suppressReceipt)) != nil,"opponent guard exact active confirmation")
        let recoveredEffect = try DemonicMahjongScoreEffects.recover(method:suppress.method,proofContext:suppress.proofContext)
        try check(recoveredEffect?.decode(try data(suppressReceipt)) != nil,"historical score effect identity")
        let baselineEffects = try JSONDecoder().decode(DemonicMahjongNativeStatus.self,from:data(effectStatus))
        var scorePage=WorkbenchState(connected:true,controls:[:])
        DemonicMahjongScoreEffects.project(&scorePage,status:baselineEffects,writable:true)
        try check(scorePage.controls["baseScore"]?.value == .null &&
            scorePage.controls["baseScore"]?.preEntry?.phase == .eligibleOwner &&
            scorePage.controls["baseScore"]?.binding == ["scoreEffectOwner":.string(owner)] &&
            scorePage.controls["fanCount"]?.value == .null,"unset actual configurable components use exact pre-entry")
        let baseEffect = try DemonicMahjongScoreEffects.Request(["effect":.string("base"),
            "scoreEffectOwner":.string(owner),"value":.integer(0)]).mutation()
        let baseApplied = effectStatus.merging(["baseScoreTarget":0,"baseScoreActive":true]) { _,new in new }
        let baseReceipt:[String:Any] = ["command":"score_effect","owner":owner,"effect":"base","requested":0,"actual":0,"status":baseApplied]
        try check(baseEffect.decode(try data(baseReceipt)) != nil,"zero base override differs from unset native setting")
        let fanEffect = try DemonicMahjongScoreEffects.Request(["effect":.string("fan"),
            "scoreEffectOwner":.string(owner),"value":.integer(1_000_000_000_000_000)]).mutation()
        let fanApplied = effectStatus.merging(["fanCountTarget":1_000_000_000_000_000,"fanCountActive":true]){_,new in new}
        let fanReceipt:[String:Any] = ["command":"score_effect","owner":owner,"effect":"fan",
            "requested":1_000_000_000_000_000,"actual":1_000_000_000_000_000,"status":fanApplied]
        try check(fanEffect.decode(try data(fanReceipt)) != nil,"96-bit native score accepts exact wide UI count")
        let unlock = try DemonicMahjongScoreEffects.LockRequest(["effect":.string("base"),
            "scoreEffectOwner":.string(owner),"locked":.bool(false)]).mutation()
        let unlockedReceipt:[String:Any] = ["command":"score_lock","owner":owner,"effect":"base","requested":0,"actual":0,
            "status":effectStatus]
        try check(unlock.decode(try data(unlockedReceipt)) != nil,"explicit purple unlock clears only native base override")
        try check(unlock.decode(try data(unlockedReceipt.merging(["status":baseApplied]){_,new in new})) == nil,
            "an actual locked zero cannot masquerade as unset")
        let baseActiveStatus=try JSONDecoder().decode(DemonicMahjongNativeStatus.self,from:data(baseApplied))
        DemonicMahjongScoreEffects.project(&scorePage,status:baseActiveStatus,writable:true)
        try check(scorePage.controls["baseScore"]?.value == .integer(0) &&
            scorePage.controls["baseScoreLock"]?.active == true && scorePage.controls["baseScoreLock"]?.value == .bool(true),
            "zero override actually locks the numeric metric")
        let challengeBaseline = native(match).merging(["oneHealthAvailable":true,"oneHealthEnabled":false,
            "oneHealth":false,"oneHealthOwner":healthOwner]){_,new in new}
        let challenge = try DemonicMahjongChallenge.Request(["challengeOwner":.string(healthOwner),"enabled":.bool(true)]).mutation()
        let oneCap = match.merging(["health":1,"maxHealth":1]){_,new in new}
        let challengeApplied = challengeBaseline.merging(["match":oneCap,"oneHealthEnabled":true,"oneHealth":true]){_,new in new}
        let challengeReceipt:[String:Any] = ["command":"one_health","owner":healthOwner,"requested":1,"actual":1,"status":challengeApplied]
        try check(challenge.decode(try data(challengeReceipt)) != nil,"one-health requires actual current physical cap1")
        try check(challenge.decode(try data(challengeReceipt.merging(["status":challengeApplied.merging(["match":match]){_,new in new}]){_,new in new})) == nil,
            "configured flag cannot confirm unchanged health maximum")
        let activeChallenge=try JSONDecoder().decode(DemonicMahjongNativeStatus.self,from:data(challengeApplied))
        let maxEdit=try DemonicMahjongMatch.VitalRequest(["vital":.string("maxHealth"),"vitalOwner":.string(healthOwner),"value":.integer(6)]).mutation()
        try check(!maxEdit.admits(activeChallenge),"ordinary cap edits cannot bypass active challenge")
        let releaseChallenge=try DemonicMahjongChallenge.Request(["challengeOwner":.string(neutral),"enabled":.bool(false)]).mutation()
        let releasedChallenge:[String:Any] = ["command":"one_health","owner":neutral,"requested":0,"actual":0,"status":challengeBaseline]
        try check(releaseChallenge.decode(try data(releasedChallenge)) != nil,"release authority verifies disabled state and actual native receipt")
        let recoveredChallenge = try DemonicMahjongChallenge.recover(method:challenge.method,proofContext:challenge.proofContext)
        try check(recoveredChallenge?.decode(try data(challengeReceipt)) != nil,"retained challenge owner and historical cap proof")
        let countStatus = native(match).merging(["drawGuardAvailable":true,"drawGuardEnabled":false,"drawGuard":false,"drawGuardOwner":drawOwner,
            "winGuardAvailable":true,"winGuardEnabled":false,"winGuard":false,"winGuardOwner":winOwner]){_,new in new}
        let keepDraw=try DemonicMahjongCountGuards.Request(["counter":.string("draws"),
            "countGuardOwner":.string(drawOwner),"locked":.bool(true)]).mutation()
        let drawEnabled=countStatus.merging(["drawGuardEnabled":true,"drawGuard":true]){_,new in new}
        let keepDrawReceipt:[String:Any]=["command":"match_count_guard","owner":drawOwner,"counter":"draws","requested":1,"actual":1,"status":drawEnabled]
        try check(keepDraw.decode(try data(keepDrawReceipt)) != nil,"actual independent draw allowance lock")
        let wrongDraw=drawEnabled.merging(["drawGuardOwner":replacement]){_,new in new}
        try check(keepDraw.decode(try data(keepDrawReceipt.merging(["status":wrongDraw]){_,new in new})) == nil,"stale draw guard owner refused")
        let keepWin=try DemonicMahjongCountGuards.Request(["counter":.string("wins"),
            "countGuardOwner":.string(winOwner),"locked":.bool(true)]).mutation()
        let winEnabled=countStatus.merging(["winGuardEnabled":true,"winGuard":true]){_,new in new}
        let keepWinReceipt:[String:Any]=["command":"match_count_guard","owner":winOwner,"counter":"wins","requested":1,"actual":1,"status":winEnabled]
        try check(keepWin.decode(try data(keepWinReceipt)) != nil,"winning-slot replenishment is independent from draw lock")
        let releaseDraw=try DemonicMahjongCountGuards.Request(["counter":.string("draws"),
            "countGuardOwner":.string(neutral),"locked":.bool(false)]).mutation()
        let dormantDraw=countStatus.merging(["match":NSNull(),"drawGuardAvailable":false,"drawGuardOwner":NSNull(),"drawGuard":NSNull(),"winGuardAvailable":false,"winGuardOwner":NSNull(),"winGuard":NSNull()]){_,new in new}
        let releaseDrawReceipt:[String:Any]=["command":"match_count_guard","owner":neutral,"counter":"draws","requested":0,"actual":0,"status":dormantDraw]
        try check(releaseDraw.decode(try data(releaseDrawReceipt)) != nil,"absent match permits exact local lock release")
        try EconomyWireFixture.run()
        try ShopWireFixture.run()
        try TileWireFixture.run()
        try KeepOfferingsWireFixture.run()

        let clear = try DemonicMahjongClearEffects.mutation(resetSpeedPreference: true)
        let clearStatus = disabled.merging(["speed":1,"speedAvailable":true,"finalScorePoints":100,"finalScoreActive":NSNull(), "finalScoreAvailable":false, "opponentScoreGuardEnabled":false,"opponentScoreGuard":NSNull(),"opponentScoreGuardAvailable":false,"baseScoreTarget":NSNull(),"fanCountTarget":NSNull(),"ordinaryScorePoints":100,"independentScorePoints":100,"keepOfferingEnabled":false,"keepOffering":NSNull(),"freeMetaEnabled":false,"freeMeta":NSNull(),"oneHealthEnabled":false,"oneHealth":NSNull(),"drawGuardEnabled":false,"drawGuard":NSNull(),"winGuardEnabled":false,"winGuard":NSNull(),"goldGuardEnabled":false,"goldGuard":NSNull(),"goldMultiplierPoints":100,"goldMultiplierActive":NSNull(),"shopStockResult":"none","shopStockPending":NSNull(),"altarGuardEnabled":false,"altarGuard":NSNull(),"eventChoice":["state":"idle","target":-1,"term":NSNull(),"owner":NSNull(),"choices":[],"available":false,"version":0],"nextDraw":["state":"idle","target":0,"owner":NSNull(),"version":0,"available":false,"faces":[]]]) { _,new in new }
        let clearReceipt: [String: Any] = ["command":"clear_effects","owner":"process","requested":1,"actual":1,"status":clearStatus]
        try check(clear.decode(try data(clearReceipt)) != nil, "clear effects confirms both guards retired and stock speed")
        let unavailableSpeed = clearStatus.merging(["speed":NSNull(),"speedAvailable":false]) { _,new in new }
        try check(clear.decode(try data(clearReceipt.merging(["status":unavailableSpeed]){_,new in new})) != nil,
            "no usable speed owner does not block confirmed local clear")
        for bad: [String:Any] in [["speed":2],["healthGuard":true],["soulGuardEnabled":true],["keepOfferingEnabled":true],["freeMetaEnabled":true],["oneHealthEnabled":true],["drawGuardEnabled":true],["winGuardEnabled":true],["goldGuardEnabled":true],["goldMultiplierPoints":175],["shopStockResult":"queued","shopStockPending":"1:10002:2"],["altarGuardEnabled":true],["eventChoice":["state":"armed","target":7]],["nextDraw":["state":"armed","target":5]],["finalScorePoints":175],["opponentScoreGuardEnabled":true],["baseScoreTarget":0],["fanCountTarget":7],["ordinaryScorePoints":125],["independentScorePoints":200]] {
            let nested = clearStatus.merging(bad){_,new in new}
            try check(clear.decode(try data(clearReceipt.merging(["status":nested]){_,new in new})) == nil,
                "clear cannot succeed on stale speed or active guard")
        }
        let clearRecovery = DemonicMahjongClearEffects.recoveryExpectation(clear.proofContext)
        try check(clearRecovery?.packet == clear.packet &&
            DemonicMahjongClearEffects.recoveryExpectation(Data("other".utf8)) == nil, "exact durable clear context")
        try check(clearRecovery.flatMap { DemonicMahjongSpeed.recoveredPreference($0,settled:true,superseded:false) } == 100,
            "confirmed Disable All recovery resets speed preference")
        let disconnect = try DemonicMahjongClearEffects.mutation(resetSpeedPreference:false)
        try check(DemonicMahjongSpeed.recoveredPreference(disconnect,settled:true,superseded:false) == nil,
            "Disconnect release does not erase desired speed")
        let speed=try DemonicMahjongSpeed.Request(points:175).mutation()
        try check(DemonicMahjongSpeed.recoveredPreference(speed,settled:true,superseded:false) == 175 &&
            DemonicMahjongSpeed.recoveredPreference(speed,settled:false,superseded:false) == nil &&
            DemonicMahjongSpeed.recoveredPreference(speed,settled:true,superseded:true) == nil,
            "historical speed proof cannot overwrite newer preference or claim unconfirmed effect")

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
        try check(page.controls["autoWin"]?.binding == ["scoreOwner": .string(owner), "sceneInstance": .integer(-20)] &&
            page.controls["playerScore"]?.binding == ["scoreOwner": .string(owner)] &&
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

        // Unified Progression workbench (Characters + Collections & Patterns).
        var progPage = WorkbenchState(connected: true, controls: [:])
        let roleCatalog = DemonicMahjongRoleUnlock.Status(catalog: [1, 4], unlocked: [1])
        let roleRow = DemonicMahjongRoles.Row(id: 1, level: 2, active: 1, passive: 2, pool: true, exclusive: false)
        DemonicMahjongProgressionWorkbench.projectCharacters(&progPage, owner: owner, catalog: roleCatalog, rows: [roleRow], writable: true)
        try check(progPage.controls["characterLevelSubject"]?.selected == .string("4") &&
                  progPage.controls["unlockCharacter"]?.subjectActions?["1"]?.hidden == true &&
                  progPage.controls["unlockCharacter"]?.allowedSubjects == ["4"] &&
                  progPage.controls["characterLevel"]?.variants?["4"]?.omitted == true &&
                  progPage.controls["characterLevel"]?.variants?["1"]?.value == .integer(2),
                  "unified character card hides unlock for owned roles and omits level inputs for locked roles")
        let unlockByChar = try DemonicMahjongRoleUnlock.Request(method: "unlock_character", params: [
            "profileOwner": .string(owner), "roleCatalog": .string("1,4"), "character": .string("4")
        ])
        try check(unlockByChar.packet == "role_unlock:\(owner):4:1,4", "character parameter routes cleanly to role_unlock")

        let spiritsCat = DemonicMahjongCollectionDiscovery.Catalog(catalog: [1, 2], discovered: [1], terms: [:],
            eligibility: .init(catalog: [2], unlocked: []))
        let relicsCat = DemonicMahjongCollectionDiscovery.Catalog(catalog: [4], discovered: [4], terms: [:],
            eligibility: .init(catalog: [4], unlocked: [4]))
        let offeringsCat = DemonicMahjongCollectionDiscovery.Catalog(catalog: [5], discovered: [], terms: [:])
        let tilesCat = DemonicMahjongCollectionDiscovery.Catalog(catalog: [9999, 10032], discovered: [9999],
            terms: ["9999": "BaoLing/Individual/9999/Name", "10032": "BaoLing/Individual/10032/Name"])
        let collections = DemonicMahjongCollectionDiscovery.Status(spirit: spiritsCat, relic: relicsCat, offering: offeringsCat, tile: tilesCat)
        let patterns = DemonicMahjongPatterns.Status(catalog: [113, 124], unlocked: [113])
        DemonicMahjongProgressionWorkbench.projectCollections(&progPage, owner: owner, collections: collections, patterns: patterns,
            writable: true, names: [:], relicTerms: [:], offeringCatalog: .init(capacity: [:], offeringLevels: [:]))
        try check(progPage.controls["collectionEntry"]?.variants?["spirit"]?.selected == .string("spirit:2") &&
                  progPage.controls["collectionEntry"]?.variants?["pattern"]?.selected == .string("pattern:124") &&
                  progPage.controls["unlockCollectionAvailability"]?.subjectActions?["spirit:1"]?.hidden == true &&
                  progPage.controls["unlockCollectionAvailability"]?.allowedSubjects == ["spirit:2", "relic:4"] &&
                  progPage.controls["unlockCollectionAvailability"]?.subjectActions?["pattern:124"]?.hidden == true &&
                  progPage.controls["collectionEntry"]?.variants?["tile"]?.choices?[0].detail?.first?.key == "demonicMahjong.choice.tileVariantTag" &&
                  progPage.controls["collectionEntry"]?.variants?["tile"]?.choices?[1].detail?.first?.key == "demonicMahjong.choice.tileSpiritTag",
                  "unified collection card selects incomplete entries, hides inapplicable availability action, and disambiguates Mantra")
        let discoverBinding = progPage.controls["unlockCollectionEntry"]!.binding!
        let routedPattern = try DemonicMahjongProgressionWorkbench.discoverEntryMutation(discoverBinding.merging([
            "category": .string("pattern"), "id": .string("pattern:124")
        ]) { _, new in new })
        let routedSpiritDisc = try DemonicMahjongProgressionWorkbench.discoverEntryMutation(discoverBinding.merging([
            "category": .string("spirit"), "id": .string("spirit:2")
        ]) { _, new in new })
        let availBinding = progPage.controls["unlockCollectionAvailability"]!.binding!
        let routedAvail = try DemonicMahjongProgressionWorkbench.unlockAvailabilityMutation(availBinding.merging([
            "category": .string("spirit"), "id": .string("spirit:2")
        ]) { _, new in new })
        try check(routedPattern.method == "unlock_pattern" && routedSpiritDisc.method == "discover_spirit_collection" &&
                  routedAvail.method == "unlock_spirit_availability",
                  "unified collection card routes strictly to exact native pattern, discovery and eligibility mutations")
        print("demonic_mahjong_match_wire_ok")
    }
}
