import Foundation

enum DemonicMahjongEligibility {
    enum Domain: Int, CaseIterable {
        case spirit,relic
        var name: String { self == .spirit ? "spirit" : "relic" }
        var action: String { self == .spirit ? "unlockSpiritAvailability" : "unlockRelicAvailability" }
        var method: String { "unlock_"+name+"_availability" }
        var discovery: DemonicMahjongCollectionDiscovery.Domain { self == .spirit ? .spirit : .relic }
    }
    struct Request {
        let owner:String
        let domain:Domain?
        let catalogs:[[Int32]]
        let requested:Int32
        var method:String {domain?.method ?? "unlock_all_availability"}
        var name:String {domain?.name ?? "all"}
        var encoding:String {catalogs.map {$0.map(String.init).joined(separator:",")}.joined(separator:";")}
        var packet:String {"eligibility:\(owner):\(domain?.rawValue ?? 2):\(requested):\(encoding)"}
        var domains:[Domain]{domain.map{[$0]} ?? Domain.allCases}
        init(method:String,params:BackendFields)throws{
            let domain=Domain.allCases.first{$0.method==method}
            let single=domain != nil
            guard single||method=="unlock_all_availability",
                  Set(params.keys)==Set(single ? ["profileOwner","eligibilityCatalog","id"] : ["profileOwner","eligibilityCatalog"]),
                  case .string(let owner)=params["profileOwner"],DemonicMahjongProgression.validToken(owner),
                  case .string(let csv)=params["eligibilityCatalog"] else{throw WorkerFailure.invalid("Invalid current acquisition eligibility catalog")}
            let groups=csv.split(separator:";",omittingEmptySubsequences:false)
            guard groups.count==(single ? 1:2)else{throw WorkerFailure.invalid("Invalid current acquisition eligibility catalog")}
            var catalogs=[[Int32]]()
            for group in groups{
                let parts=group.split(separator:",",omittingEmptySubsequences:false)
                let ids=parts.compactMap{Int32($0)}
                guard ids.count==parts.count,DemonicMahjongPatterns.Status(catalog:ids,unlocked:[]).consistent,
                      ids.map(String.init).joined(separator:",")==group else{throw WorkerFailure.invalid("Invalid current acquisition eligibility catalog")}
                catalogs.append(ids)
            }
            var requested:Int32=0
            if single{
                guard case .string(let text)=params["id"],let id=Int32(text),String(id)==text,
                      catalogs[0].contains(id)else{throw WorkerFailure.invalid("Invalid current acquisition eligibility entry")}
                requested=id
            }
            self.owner=owner;self.domain=domain;self.catalogs=catalogs;self.requested=requested
        }
        func admits(owner:String?,status:DemonicMahjongCollectionDiscovery.Status?)->Bool{
            guard owner?.utf8.elementsEqual(self.owner.utf8)==true,let status else{return false}
            for (d,expected) in zip(domains,catalogs){
                guard let actual=status[d.discovery]?.eligibilityCatalog,actual.catalog==expected else{return false}
            }
            return true
        }
        func confirms(command:String,echoedOwner:String,echoedDomain:String,requested:Int32,actual:Int32?,
                      statusOwner:String?,status:DemonicMahjongCollectionDiscovery.Status?)->Bool{
            guard command=="eligibility",echoedOwner==owner,echoedDomain==name,requested==self.requested,
                  actual==requested,admits(owner:statusOwner,status:status),let status else{return false}
            for (d,ids) in zip(domains,catalogs){
                let actual=Set(status[d.discovery]!.eligibilityCatalog!.unlocked)
                if requested==0 ? actual != Set(ids) : !actual.contains(requested){return false}
            }
            return true
        }
    }
    /// The two actions share the existing discovery selection; only the
    /// actually eligible native subset authorizes acquisition unlock.
    static func project(_ state:inout WorkbenchState,owner:String?,status:DemonicMahjongCollectionDiscovery.Status?,writable:Bool){
        let unavailable=WorkbenchState.Text("demonicMahjong.issue.profileUnavailable")
        let currentOwner=state.connected ? owner.flatMap{DemonicMahjongProgression.validToken($0) ? $0:nil}:nil
        var groups=[String]()
        for domain in Domain.allCases{
            guard let owner=currentOwner,let catalog=status?[domain.discovery]?.eligibilityCatalog else{
                state.controls[domain.action] = .init(issue:unavailable,allowedSubjects:[])
                continue
            }
            groups.append(catalog.encodedCatalog)
            let binding:BackendFields=["profileOwner":.string(owner),"eligibilityCatalog":.string(catalog.encodedCatalog)]
            state.controls[domain.action] = .init(issue:writable ? nil:unavailable,binding:writable ? binding:nil,
                                                  allowedSubjects:writable ? catalog.catalog.map(String.init):[])
        }
        let bulk:BackendFields?=writable&&groups.count==Domain.allCases.count ? currentOwner.map{
            ["profileOwner":.string($0),"eligibilityCatalog":.string(groups.joined(separator:";"))]
        }:nil
        state.controls["unlockAllAvailability"] = .init(issue:bulk==nil ? unavailable:nil,binding:bulk)
    }
}
