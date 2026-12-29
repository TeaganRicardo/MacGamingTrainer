import Foundation

enum DemonicMahjongShop {
    private static func available(_ status: DemonicMahjongNativeStatus) -> Bool {
        status.shopRefreshAvailable == true && status.shopOwner.map(DemonicMahjongMatch.validOwner) == true &&
            status.shopRefreshCount.map { $0 >= 0 && $0 < Int32.max } == true
    }
    struct RefreshRequest: Codable {
        let owner: String
        let next: Int32
        init(_ params: BackendFields) throws {
            guard Set(params.keys) == ["shopOwner","nextRefreshCount"],
                  case .string(let owner) = params["shopOwner"],DemonicMahjongMatch.validOwner(owner),
                  let raw=params["nextRefreshCount"]?.number,let next=Int32(exactly:raw),next>0 else {
                throw WorkerFailure.invalid("Invalid current shop refresh.")
            }
            self.owner=owner;self.next=next
        }
        private var valid: Bool {DemonicMahjongMatch.validOwner(owner) && next>0}
        private func admits(_ status:DemonicMahjongNativeStatus)->Bool {
            status.runtimeReady && DemonicMahjongShop.available(status) &&
                status.shopOwner==owner && status.shopRefreshCount == next-1
        }
        private struct NativeReceipt:Decodable {
            let command,owner:String
            let requested:Int32
            let actual:Int32?
            let status:DemonicMahjongNativeStatus
        }
        private func decode(_ data:Data)->DemonicMahjongMutation.Receipt? {
            guard let proof=try? JSONDecoder().decode(NativeReceipt.self,from:data),
                  proof.command=="refresh_shop",proof.owner==owner,proof.requested==next,proof.actual==next,
                  proof.status.consistent,proof.status.runtimeReady,proof.status.shopRefreshCount==next else{return nil}
            // Native ordinary refresh initiation advances the count and
            // invalidates the previous generation. Its asynchronous UI may
            // still be rebuilding; a replacement owner is not stale proof.
            return .init(status:proof.status,proof:["command":proof.command,"owner":owner,"requested":next,"actual":next])
        }
        func mutation()throws->DemonicMahjongMutation {
            guard valid else{throw WorkerFailure.invalid("Invalid shop refresh identity.")}
            return .init(method:"refresh_shop",packet:Data("refresh_shop:\(owner):\(next)".utf8),
                proofContext:try JSONEncoder().encode(self),
                definiteRefusals:[-20:WorkerFailure("stale_action","demonicMahjong.issue.shopUnavailable")],
                admits:admits,decode:decode)
        }
    }
    struct StockKey: Equatable {
        let type,id,rarity:Int32
        init?(_ value:String){
            let parts=value.split(separator:":",omittingEmptySubsequences:false)
            guard parts.count==3,let type=Int32(parts[0]),let id=Int32(parts[1]),let rarity=Int32(parts[2]),
                  (1...5).contains(type),id>0,rarity>=0,
                  "\(type):\(id):\(rarity)"==value else{return nil}
            self.type=type;self.id=id;self.rarity=rarity
        }
        var key:String{"\(type):\(id):\(rarity)"}
        func label(language:String,names:DemonicMahjongInventory.NameTerms)->String{
            let domain:[Int32:String]=[1:"spirit",2:"tile",3:"tile",4:"relic",5:"offering"]
            let prefix:[Int32:String]=[1:"LingYong",4:"Relic",5:"Offering"]
            let domainLabel=BackendFiles.localizedText("demonicMahjong.shop.type." + domain[type]!,language)
            let translated:String?
            if type==2||type==3 {
                translated=BackendFiles.localizedTextIfPresent("demonicMahjong.tileCollection."+String(id),language)
            }else if let p=prefix[type]{
                let matching=Set(names.compactMap{term,langs in
                    term.hasPrefix("\(p)/Individual/\(id)_") ? langs[language]:nil
                })
                translated=matching.count==1 ? matching.first:nil
            }else{translated=nil}
            return BackendFiles.localizedText("demonicMahjong.shop.stockLabel",language,
                [translated ?? domainLabel+" #"+String(id),String(rarity)])
        }
    }
    private static func stockConsistent(_ status:DemonicMahjongNativeStatus)->Bool {
        guard let choices=status.shopStockChoices,choices.count<=1024,
              Set(choices).count==choices.count,choices.allSatisfy({StockKey($0) != nil}),
              let result=status.shopStockResult else{return false}
        if let owner=status.shopStockOwner {
            guard DemonicMahjongMatch.validOwner(owner),available(status),status.shopOwner==owner,!choices.isEmpty else{return false}
        }else if !choices.isEmpty{return false}
        if let pendingOwner = status.shopStockPendingOwner {
            guard result == "queued", DemonicMahjongMatch.validOwner(pendingOwner) else { return false }
        }
        switch result {
        case "none","missed":return status.shopStockPending==nil && status.shopStockActual==nil
        case "queued":return status.shopStockPending.flatMap(StockKey.init) != nil && status.shopStockActual==nil
        case "applied":return status.shopStockActual.flatMap(StockKey.init) != nil && status.shopStockPending==nil
        default:return false
        }
    }
    struct StockRequest:Codable {
        let owner,key:String
        var cancel:Bool { key == "cancel" }
        init(_ params:BackendFields)throws{
            guard Set(params.keys)==["shopStockOwner","id"],case .string(let owner)=params["shopStockOwner"],
                  DemonicMahjongMatch.validOwner(owner),case .string(let key)=params["id"],key == "cancel" || StockKey(key) != nil else{
                throw WorkerFailure.invalid("Invalid current native shop stock choice.")
            }
            self.owner=owner;self.key=key
        }
        private var valid:Bool { DemonicMahjongMatch.validOwner(owner) && (cancel || StockKey(key) != nil) }
        private func admits(_ status:DemonicMahjongNativeStatus)->Bool {
            guard status.runtimeReady, stockConsistent(status) else { return false }
            if cancel {
                return status.shopStockResult == "queued" && status.shopStockPendingOwner == owner
            }
            return status.shopStockResult != "queued" && status.shopStockOwner == owner && status.shopStockChoices?.contains(key) == true
        }
        private struct NativeReceipt:Decodable {
            let command,owner,stock:String
            let requested:Int32
            let actual:Int32?
            let status:DemonicMahjongNativeStatus
        }
        private func decode(_ data:Data)->DemonicMahjongMutation.Receipt? {
            let target:Int32 = cancel ? 0 : 1
            guard let proof=try? JSONDecoder().decode(NativeReceipt.self,from:data),
                  proof.command=="choose_shop_stock",proof.owner==owner,proof.stock==key,
                  proof.requested==target,proof.actual==target,proof.status.consistent,proof.status.runtimeReady,
                  stockConsistent(proof.status) else{return nil}
            if cancel {
                guard proof.status.shopStockResult == "none", proof.status.shopStockPendingOwner == nil,
                      proof.status.shopStockPending == nil, proof.status.shopStockActual == nil else { return nil }
            } else {
                guard proof.status.shopStockResult == "queued", proof.status.shopStockPending == key,
                      proof.status.shopStockActual == nil,
                      proof.status.shopStockPendingOwner.map(DemonicMahjongMatch.validOwner) == true else { return nil }
            }
            // Queue/cancel are exact intent receipts only; neither asserts
            // that a requested item has appeared in the game's current stock.
            return .init(status:proof.status,proof:["command":proof.command,"owner":owner,"stock":key,"queued":!cancel])
        }
        func mutation()throws->DemonicMahjongMutation {
            guard valid else{throw WorkerFailure.invalid("Invalid shop stock identity.")}
            return .init(method:"choose_shop_stock",packet:Data("choose_shop_stock:\(owner):\(key)".utf8),
                proofContext:try JSONEncoder().encode(self),
                definiteRefusals:[-20:WorkerFailure("stale_action","demonicMahjong.issue.shopUnavailable")],admits:admits,decode:decode)
        }
    }
    static func recover(method:String,proofContext:Data)throws->DemonicMahjongMutation? {
        switch method {
        case "refresh_shop":return try JSONDecoder().decode(RefreshRequest.self,from:proofContext).mutation()
        case "choose_shop_stock":return try JSONDecoder().decode(StockRequest.self,from:proofContext).mutation()
        default:return nil
        }
    }
    static func project(_ state:inout WorkbenchState,status:DemonicMahjongNativeStatus?,writable:Bool,names:DemonicMahjongInventory.NameTerms=[:]) {
        let binding:BackendFields? = state.connected && writable ? status.flatMap { s in
            guard available(s),let owner=s.shopOwner,let count=s.shopRefreshCount else{return nil}
            return ["shopOwner":.string(owner),"nextRefreshCount":.integer(Int64(count)+1)]
        }:nil
        state.controls["refreshShop"] = .init(issue:binding==nil ? .init("demonicMahjong.issue.shopUnavailable"):nil,binding:binding)
        let stockIssue=WorkbenchState.Text("demonicMahjong.issue.shopStockUnavailable")
        guard state.connected,let status,stockConsistent(status) else{
            state.controls["shopStockChoice"] = .init(issue:stockIssue,choices:[])
            state.controls["chooseShopStock"] = .init(issue:stockIssue);return
        }
        if status.shopStockResult == "queued", let pending = status.shopStockPending.flatMap(StockKey.init) {
            let choice = WorkbenchState.Choice(id:"cancel", names:["en":pending.label(language:"en",names:names),
                "zh-CN":pending.label(language:"zh-CN",names:names)])
            let token: BackendFields? = writable ? status.shopStockPendingOwner.map { ["shopStockOwner":.string($0)] } : nil
            state.controls["shopStockChoice"] = .init(value:.string("cancel"),choices:[choice],inputEnabled:false)
            state.controls["chooseShopStock"] = .init(issue:token==nil ? stockIssue:nil,binding:token,
                button:.init(token != nil ? "host.cancel" : "demonicMahjong.shop.stockQueuedButton"),latched:token != nil)
            return
        }
        let button:WorkbenchState.Text? = switch status.shopStockResult {
        case "applied": .init("demonicMahjong.shop.stockAppliedButton")
        case "missed": .init("demonicMahjong.shop.stockMissedButton")
        default:nil
        }
        guard let owner=status.shopStockOwner,let raw=status.shopStockChoices,!raw.isEmpty else{
            state.controls["shopStockChoice"] = .init(issue:stockIssue,choices:[])
            state.controls["chooseShopStock"] = .init(issue:stockIssue,button:button);return
        }
        let choices=raw.compactMap(StockKey.init).map { item in
            WorkbenchState.Choice(id:item.key,names:["en":item.label(language:"en",names:names),
                "zh-CN":item.label(language:"zh-CN",names:names)])
        }
        let selected=status.shopStockPending.flatMap{raw.contains($0) ? $0:nil}
            ?? status.shopStockActual.flatMap{raw.contains($0) ? $0:nil} ?? raw[0]
        let token:BackendFields=["shopStockOwner":.string(owner)]
        state.controls["shopStockChoice"] = .init(choices:choices,selected:.string(selected),selectionOwner:token)
        state.controls["chooseShopStock"] = .init(issue:writable ? nil:stockIssue,binding:writable ? token:nil,button:button)

    }
}
