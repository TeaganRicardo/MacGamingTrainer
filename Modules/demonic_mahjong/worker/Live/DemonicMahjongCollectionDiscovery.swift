import Foundation

enum DemonicMahjongCollectionDiscovery {
    enum Domain: Int, CaseIterable {
        case spirit, relic, offering, tile
        var name: String {
            switch self { case .spirit: "spirit"; case .relic: "relic"; case .offering: "offering"; case .tile: "tile" }
        }
        var action: String {
            switch self {
            case .spirit: "unlockSpiritCollection"
            case .relic: "unlockRelicCollection"
            case .offering: "unlockOfferingCollection"
            case .tile: "unlockTileCollection"
            }
        }
        var method: String { "discover_" + name + "_collection" }
    }
    struct Catalog: Codable {
        let catalog, discovered: [Int32]
        let terms: [String:String]
        let eligibility: DemonicMahjongPatterns.Status?
        init(catalog: [Int32], discovered: [Int32], terms: [String:String], eligibility: DemonicMahjongPatterns.Status? = nil) {
            self.catalog=catalog;self.discovered=discovered;self.terms=terms;self.eligibility=eligibility
        }
        var eligibilityCatalog: DemonicMahjongPatterns.Status? {
            guard let eligibility,eligibility.consistent,Set(eligibility.catalog).isSubset(of:Set(catalog)) else{return nil}
            return eligibility
        }
        var consistent: Bool {
            DemonicMahjongPatterns.Status(catalog: catalog, unlocked: discovered).consistent &&
                terms.keys.allSatisfy { key in Int32(key).map { catalog.contains($0) && String($0) == key } ?? false }
        }
        var encoding: String { catalog.map(String.init).joined(separator:",") }
    }
    struct Status: Codable {
        let spirit, relic, offering, tile: Catalog?
        subscript(domain: Domain) -> Catalog? {
            switch domain { case .spirit: spirit; case .relic: relic; case .offering: offering; case .tile: tile }
        }
    }

    struct Request {
        let owner: String
        let domain: Domain?
        let ids: [[Int32]]
        let requested: Int32
        var method: String { domain?.method ?? "discover_all_collections" }
        var domainName: String { domain?.name ?? "all" }
        var encoding: String { ids.map { $0.map(String.init).joined(separator:",") }.joined(separator:";") }
        var packet: String { "discover:\(owner):\(domain?.rawValue ?? 4):\(requested):\(encoding)" }
        var domains: [Domain] { domain.map { [$0] } ?? Domain.allCases }

        init(method: String,params: BackendFields) throws {
            let domain = Domain.allCases.first { $0.method == method }
            let single = domain != nil
            guard single || method == "discover_all_collections",
                  Set(params.keys) == Set(single ? ["profileOwner","collectionCatalog","id"] : ["profileOwner","collectionCatalog"]),
                  case .string(let owner) = params["profileOwner"], DemonicMahjongProgression.validToken(owner),
                  case .string(let csv) = params["collectionCatalog"] else {
                throw WorkerFailure.invalid("Invalid current collection catalog")
            }
            let groups = csv.split(separator:";",omittingEmptySubsequences:false)
            guard groups.count == (single ? 1 : 4) else { throw WorkerFailure.invalid("Invalid current collection catalog") }
            var ids = [[Int32]]()
            for group in groups {
                let parts = group.split(separator:",",omittingEmptySubsequences:false)
                let parsed = parts.compactMap { Int32($0) }
                guard parsed.count == parts.count, DemonicMahjongPatterns.Status(catalog:parsed,unlocked:[]).consistent,
                      parsed.map(String.init).joined(separator:",") == group else {
                    throw WorkerFailure.invalid("Invalid current collection catalog")
                }
                ids.append(parsed)
            }
            var requested: Int32 = 0
            if single {
                guard case .string(let text) = params["id"], let id=Int32(text), String(id)==text,
                      ids[0].contains(id) else { throw WorkerFailure.invalid("Invalid selected collection entry") }
                requested=id
            }
            self.owner=owner;self.domain=domain;self.ids=ids;self.requested=requested
        }
        func admits(owner: String?,status: Status?) -> Bool {
            guard owner?.utf8.elementsEqual(self.owner.utf8)==true,let status else { return false }
            for (d,expected) in zip(domains,ids) {
                guard let current=status[d],current.consistent,current.catalog==expected else { return false }
            }
            return true
        }
        func confirms(command: String,echoedOwner: String,echoedDomain: String,requested: Int32,actual: Int32?,
                      statusOwner: String?,status: Status?) -> Bool {
            guard command=="discover",echoedOwner==owner,echoedDomain==domainName,
                  requested==self.requested,actual==requested,admits(owner:statusOwner,status:status),let status else { return false }
            for (d,expected) in zip(domains,ids) {
                let discovered=Set(status[d]!.discovered)
                if requested==0 ? discovered != Set(expected) : !discovered.contains(requested) { return false }
            }
            return true
        }
    }

    static func project(_ state: inout WorkbenchState,owner: String?,status: Status?,writable: Bool,
                        names: DemonicMahjongInventory.NameTerms = [:]) {
        let unavailable=WorkbenchState.Text("demonicMahjong.issue.profileUnavailable")
        let currentOwner=state.connected ? owner.flatMap { DemonicMahjongProgression.validToken($0) ? $0 : nil } : nil
        var groups=[String]()
        for domain in Domain.allCases {
            guard let owner=currentOwner,let catalog=status?[domain],catalog.consistent else {
                state.controls[domain.action+"Choice"] = .init(issue:unavailable,choices:[])
                state.controls[domain.action] = .init(issue:unavailable)
                continue
            }
            groups.append(catalog.encoding)
            let binding: BackendFields=["profileOwner":.string(owner),"collectionCatalog":.string(catalog.encoding)]
            let choices=catalog.catalog.map { id -> WorkbenchState.Choice in
                var translations=[String:String]()
                let term=catalog.terms[String(id)]
                for language in ["zh-CN","en"] {
                    let name: String?
                    if domain == .tile, term == "BaoLing/Individual/\(id)/Name" {
                        name=BackendFiles.localizedTextIfPresent("demonicMahjong.tileCollection."+String(id),language)
                    } else if let term {
                        // Native captures this exact resource key from the actual
                        // catalog object. Its lexical ID/prefix need not equal
                        // the native enum (including installed DLC tributes).
                        name=names[term]?[language]
                    } else { name=nil }
                    translations[language]=name ?? BackendFiles.localizedText("demonicMahjong.input.collectionID",language,[String(id)])
                }
                return .init(id:String(id),names:translations)
            }
            state.controls[domain.action+"Choice"] = .init(choices:choices,selected:.string(choices[0].id),selectionOwner:binding)
            let subjects = domain == .spirit || domain == .relic ? (writable ? choices.map(\.id) : []) : nil
            state.controls[domain.action] = .init(issue:writable ? nil : unavailable,binding:writable ? binding : nil,allowedSubjects:subjects)
        }
        let bulk: BackendFields?=writable && groups.count==Domain.allCases.count ? currentOwner.map {
            ["profileOwner":.string($0),"collectionCatalog":.string(groups.joined(separator:";"))]
        } : nil
        state.controls["unlockAllCollections"] = .init(issue:bulk==nil ? unavailable : nil,binding:bulk)
    }
}
