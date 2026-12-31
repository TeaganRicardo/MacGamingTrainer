import Foundation

enum ShopWireFixture {
    private struct Failure:Error{let message:String}
    private static func check(_ value:Bool,_ message:String)throws{guard value else{throw Failure(message:message)}}
    static func run()throws {
        let owner="11112222333344445555666677778888",replacement="aaaa2222333344445555666677778888"
        let target="1:10002:2",other="4:10002:2"
        let exactTerm="LingYong/Individual/10002_exact/Name", competingTerm="LingYong/Individual/10002_other/Name"
        let nameTerms:DemonicMahjongInventory.NameTerms=[exactTerm:["en":"Exact figurine","zh-CN":"正确灵俑"],
            competingTerm:["en":"Other figurine","zh-CN":"其他灵俑"]]
        func bytes(_ x:[String:Any])throws->Data{try JSONSerialization.data(withJSONObject:x)}
        let initial:[String:Any]=["command":"status","runtimeReady":true,"managerObservation":"present","managerInstance":1,
            "globalObservation":"present","globalInstance":2,"saveObservation":"present","saveSlot":0,"hasSaver":true,
            "currencyWritable":false,"shopOwner":owner,"shopRefreshCount":4,"shopRefreshAvailable":true,
            "shopStockOwner":owner,"shopStockChoices":[target,other],"shopStockTerms":[target:exactTerm],"shopStockResult":"none"]
        let status=try JSONDecoder().decode(DemonicMahjongNativeStatus.self,from:bytes(initial))
        let refresh=try DemonicMahjongShop.RefreshRequest(["shopOwner":.string(owner),"nextRefreshCount":.integer(5)]).mutation()
        try check(refresh.admits(status)&&String(decoding:refresh.packet,as:UTF8.self)=="refresh_shop:\(owner):5","exact refresh generation")
        let stale=try DemonicMahjongShop.RefreshRequest(["shopOwner":.string(owner),"nextRefreshCount":.integer(6)]).mutation()
        try check(!stale.admits(status),"refresh count cannot skip a generation")
        let after=initial.merging(["shopOwner":NSNull(),"shopRefreshCount":5,"shopRefreshAvailable":false,
            "shopStockOwner":NSNull(),"shopStockChoices":[],"shopStockTerms":[:]]){_,n in n}
        let receipt:[String:Any]=["command":"refresh_shop","owner":owner,"requested":5,"actual":5,"status":after]
        try check(refresh.decode(try bytes(receipt)) != nil,"ordinary refresh initiation confirms while native UI generates")
        try check(refresh.decode(try bytes(receipt.merging(["status":initial]){_,n in n})) == nil,"unchanged count is not a receipt")
        let choose=try DemonicMahjongShop.StockRequest(["shopStockOwner":.string(owner),"id":.string(target)]).mutation()
        try check(choose.admits(status),"choice from observed native candidate pool")
        let wrong=try DemonicMahjongShop.StockRequest(["shopStockOwner":.string(owner),"id":.string("1:10003:2")]).mutation()
        try check(!wrong.admits(status),"unobserved item cannot be queued")
        let queued=initial.merging(["shopStockResult":"queued","shopStockPending":target,"shopStockPendingTerm":exactTerm,"shopStockPendingOwner":replacement]){_,n in n}
        let chooseReceipt:[String:Any]=["command":"choose_shop_stock","owner":owner,"stock":target,"requested":1,"actual":1,"status":queued]
        try check(choose.decode(try bytes(chooseReceipt)) != nil,"queue receipt verifies exact intent only")
        let applied=queued.merging(["shopStockResult":"applied","shopStockPending":NSNull(),"shopStockPendingTerm":NSNull(),"shopStockPendingOwner":NSNull(),"shopStockActual":target,"shopStockActualTerm":exactTerm]){_,n in n}
        try check(choose.decode(try bytes(chooseReceipt.merging(["status":applied]){_,n in n})) == nil,
            "actual offer proof is distinct from queued command receipt")
        let recovered=try DemonicMahjongShop.recover(method:choose.method,proofContext:choose.proofContext)
        try check(recovered?.decode(try bytes(chooseReceipt)) != nil,"exact retained queued intent")
        var page=WorkbenchState(connected:true,controls:[:])
        DemonicMahjongShop.project(&page,status:status,writable:true,names:nameTerms)
        try check(page.controls["refreshShop"]?.binding==["shopOwner":.string(owner),"nextRefreshCount":.integer(5)] &&
            page.controls["shopStockChoice"]?.selectionOwner==["shopStockOwner":.string(owner)] &&
            page.controls["shopStockChoice"]?.choices?.map(\.id)==[target,other],"actual generation binds stock picker")
        let firstChoice=page.controls["shopStockChoice"]?.choices?.first
        try check(firstChoice?.names?["en"]=="Exact figurine" && firstChoice?.names?["zh-CN"]=="正确灵俑" &&
            firstChoice?.menu?["zh-CN"]=="灵俑" && firstChoice?.menu?["en"]=="Figurine" &&
            firstChoice?.detail?.first?.key=="demonicMahjong.shop.stockRarity" && firstChoice?.detail?.first?.arguments==["2"],
            "exact actual term bypasses ambiguous numeric prefix, groups by category menu, and keeps rarity as detail")
        let poorStatus=try JSONDecoder().decode(DemonicMahjongNativeStatus.self,from:bytes(initial.merging(
            ["shopRefreshSufficient":false]){_,n in n}))
        DemonicMahjongShop.project(&page,status:poorStatus,writable:true,names:nameTerms)
        try check(page.controls["refreshShop"]?.binding==nil &&
            page.controls["refreshShop"]?.issue?.key=="demonicMahjong.issue.insufficientCoins" &&
            page.controls["chooseShopStock"]?.binding==["shopStockOwner":.string(owner)],
            "insufficient coins disables refreshShop early without blocking shop stock queuing")
        let bao=try JSONDecoder().decode(DemonicMahjongNativeStatus.self,from:bytes(initial.merging(
            ["shopStockChoices":["2:12345:2","3:12345:2"],"shopStockTerms":[:]]){_,n in n}))
        DemonicMahjongShop.project(&page,status:bao,writable:true,names:nameTerms)
        let fallback=page.controls["shopStockChoice"]?.choices?.map{ $0.names?["zh-CN"] }
        try check(fallback==["宝牌 #12345","牌灵 #12345"],"BaoPai and tile Spirit are distinct native kinds")
        let queuedStatus=try JSONDecoder().decode(DemonicMahjongNativeStatus.self,from:bytes(queued))
        DemonicMahjongShop.project(&page,status:queuedStatus,writable:true,names:nameTerms)
        try check(page.controls["chooseShopStock"]?.button?.key=="host.cancel" &&
            page.controls["chooseShopStock"]?.latched==true &&
            page.controls["chooseShopStock"]?.binding==["shopStockOwner":.string(replacement)] &&
            page.controls["shopStockChoice"]?.value == .string("cancel") &&
            page.controls["shopStockChoice"]?.choices?.first?.names?["en"]=="Exact figurine" &&
            page.controls["shopStockChoice"]?.inputEnabled==false,"queued reversible intent freezes selection and offers Cancel")
        let cancel=try DemonicMahjongShop.StockRequest(["shopStockOwner":.string(replacement),"id":.string("cancel")]).mutation()
        try check(cancel.admits(queuedStatus) && !choose.admits(queuedStatus),"cancel uses exact queued authority, not old picker")
        let oldCancel=try DemonicMahjongShop.StockRequest(["shopStockOwner":.string(owner),"id":.string("cancel")]).mutation()
        try check(!oldCancel.admits(queuedStatus),"previous picker token cannot cancel new intent")
        let cancelled:[String:Any]=["command":"choose_shop_stock","owner":replacement,"stock":"cancel","requested":0,"actual":0,"status":initial]
        try check(cancel.decode(try bytes(cancelled)) != nil,"neutral cancel confirmed only on empty intent")
        try check(cancel.decode(try bytes(cancelled.merging(["status":queued]){_,n in n})) == nil,"stale queue not release proof")
        let recoveredCancel=try DemonicMahjongShop.recover(method:cancel.method,proofContext:cancel.proofContext)
        try check(recoveredCancel?.decode(try bytes(cancelled)) != nil,"same exact retained cancellation proof")
        let committed=queued.merging(["shopStockPendingOwner":NSNull()]){_,n in n}
        let committedStatus=try JSONDecoder().decode(DemonicMahjongNativeStatus.self,from:bytes(committed))
        DemonicMahjongShop.project(&page,status:committedStatus,writable:true)
        try check(!cancel.admits(committedStatus) && page.controls["chooseShopStock"]?.binding==nil &&
            page.controls["chooseShopStock"]?.button?.key=="demonicMahjong.shop.stockQueuedButton","cannot undo a choice already submitted to native generation")
        let appliedStatus=try JSONDecoder().decode(DemonicMahjongNativeStatus.self,from:bytes(applied))
        DemonicMahjongShop.project(&page,status:appliedStatus,writable:true)
        try check(page.controls["chooseShopStock"]?.button?.key=="demonicMahjong.shop.stockAppliedButton","actual offer visible distinctly")
        let replaced=initial.merging(["shopOwner":replacement,"shopStockOwner":owner]){_,n in n}
        let replacedStatus=try JSONDecoder().decode(DemonicMahjongNativeStatus.self,from:bytes(replaced))
        try check(!choose.admits(replacedStatus),"stock selection cannot cross generation owner")
        let altarInitial=initial.merging(["altarOwner":owner,"altarRemaining":0,"altarGuardAvailable":false,
            "altarGuardEnabled":false,"altarGuard":NSNull(),"altarForceAvailable":true]){_,new in new}
        let altarStatus=try JSONDecoder().decode(DemonicMahjongNativeStatus.self,from:bytes(altarInitial))
        let force=try DemonicMahjongAltar.ForceRequest(["altarOwner":.string(owner)]).mutation()
        try check(force.admits(altarStatus) && String(decoding:force.packet,as:UTF8.self)=="altar_reroll:\(owner)",
            "force only on exact exhausted native altar")
        let positive=altarInitial.merging(["altarRemaining":2,"altarForceAvailable":false,"altarGuardAvailable":true,"altarGuard":false]){_,new in new}
        let positiveStatus=try JSONDecoder().decode(DemonicMahjongNativeStatus.self,from:bytes(positive))
        try check(!force.admits(positiveStatus),"ordinary reroll is not an exhausted force action")
        let forceProof:[String:Any]=["command":"altar_reroll","owner":owner,"requested":1,"actual":1,
            "status":altarInitial.merging(["altarOwner":replacement]){_,new in new}]
        try check(force.decode(try bytes(forceProof)) != nil,"new exact native list generation proves force reroll")
        try check(force.decode(try bytes(forceProof.merging(["status":altarInitial]){_,new in new})) == nil,
            "unchanged generation cannot prove reroll")
        let recoveredForce=try DemonicMahjongAltar.recover(force.proofContext)
        try check(recoveredForce.decode(try bytes(forceProof)) != nil,"retained proof is exact force request")
        let guardRequest=try DemonicMahjongScopedToggle.Request(kind:.altarGuard,params:["altarOwner":.string(owner),"enabled":.bool(true)]).mutation()
        try check(guardRequest.admits(positiveStatus) && !guardRequest.admits(altarStatus),"no-deduction guard needs a real ordinary allowance")
        let guardProof:[String:Any]=["command":"altar_guard","owner":owner,"requested":1,"actual":1,
            "status":positive.merging(["altarGuardEnabled":true,"altarGuard":true]){_,new in new}]
        try check(guardRequest.decode(try bytes(guardProof)) != nil,"guard confirms active exact owner")
        try check(guardRequest.decode(try bytes(guardProof.merging(["status":positive]){_,new in new})) == nil,
            "uninstalled effect never completes")
        DemonicMahjongAltar.project(&page,status:altarStatus,writable:true)
        try check(page.controls["forceAltarReroll"]?.binding==["altarOwner":.string(owner)],"exhausted altar action uses current generation")
        DemonicMahjongAltar.project(&page,status:positiveStatus,writable:true)
        try check(page.controls["forceAltarReroll"]?.binding==nil,"ordinary button available; no forced reroll")
        let corpseInitial=initial.merging(["corpsePoison":["owner":owner,"count":7]]){_,new in new}
        let corpseStatus=try JSONDecoder().decode(DemonicMahjongNativeStatus.self,from:bytes(corpseInitial))
        let corpse=try DemonicMahjongCorpsePoison.Request(["corpsePoisonOwner":.string(owner)]).mutation()
        try check(corpse.admits(corpseStatus) && String(decoding:corpse.packet,as:UTF8.self)=="clear_corpse_poison:\(owner)",
            "exact current player corpse poison owner")
        let corpseCleared=initial.merging(["corpsePoison":["owner":owner,"count":0]]){_,new in new}
        let corpseProof:[String:Any]=["command":"clear_corpse_poison","owner":owner,"requested":0,"actual":0,"status":corpseCleared]
        try check(corpse.decode(try bytes(corpseProof)) != nil,"native aggregate is zero after actual clear")
        try check(corpse.decode(try bytes(corpseProof.merging(["status":corpseInitial]){_,new in new})) == nil,
            "stale nonzero aggregate does not prove clear")
        let corpseOther=initial.merging(["corpsePoison":["owner":replacement,"count":0]]){_,new in new}
        try check(corpse.decode(try bytes(corpseProof.merging(["status":corpseOther]){_,new in new})) == nil,
            "clear cannot confirm another player's debuff")
        let corpseRecovered=try DemonicMahjongCorpsePoison.recover(corpse.proofContext)
        try check(corpseRecovered.decode(try bytes(corpseProof)) != nil,"exact retained corpse clear")
        print("demonic_mahjong_shop_wire_ok")
    }
}
