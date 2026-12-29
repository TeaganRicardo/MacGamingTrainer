import Foundation

enum DemonicMahjongMapSpirits {
    struct Status: Decodable {
        let owner: String
        let version: Int32
        let owned: [Int32]
        let eligible: [[Int32]]?
        let canAdd: Bool
        let ownedTerms: [Int32]?
        let canReplace: Bool?
        static func validChoice(_ row: [Int32]) -> Bool {
            row.count == 2 && (1..<10000).contains(row[0]) && row[1] >= 0
        }
        var consistent: Bool {
            DemonicMahjongMatch.validOwner(owner) && owned.count <= 512 && owned.allSatisfy { $0 > 0 } &&
                (ownedTerms.map { $0.count == owned.count && $0.allSatisfy { $0 >= -1 } } ?? true) &&
                (eligible.map { $0.count <= 1024 && $0.allSatisfy(Self.validChoice) && Set($0.map { $0[0] }).count == $0.count } ?? true)
        }
        var binding: BackendFields {
            ["mapSpiritOwner":.string(owner),"mapSpiritVersion":.integer(Int64(version)),
             "mapSpiritOwned":.array(owned.map { .integer(Int64($0)) })]
        }
        func subject(_ index: Int) -> String { "\(version):\(index):\(owned[index])" }
    }
    struct Request: Codable {
        let owner: String
        let version,id,term: Int32
        let owned: [Int32]
        var selection: String { "\(version):\(id):\(term):\(owned.count)" }
        var packet: String { "map_spirit_acquire:\(owner):\(selection)" }
        init(_ params: BackendFields) throws {
            guard Set(params.keys)==["mapSpiritOwner","mapSpiritVersion","mapSpiritOwned","id"],
                  case .string(let owner)=params["mapSpiritOwner"],DemonicMahjongMatch.validOwner(owner),
                  let raw=params["mapSpiritVersion"]?.number,let version=Int32(exactly:raw),
                  case .array(let values)=params["mapSpiritOwned"],values.count<=512,
                  case .string(let choice)=params["id"] else { throw WorkerFailure.invalid("Invalid Figurine acquisition owner.") }
            let fields=choice.split(separator:":",omittingEmptySubsequences:false)
            guard fields.count==2,let id=Int32(fields[0]),let term=Int32(fields[1]),Status.validChoice([id,term]) else {
                throw WorkerFailure.invalid("Invalid native Figurine choice.")
            }
            let owned=values.compactMap { $0.number.flatMap(Int32.init(exactly:)) }
            guard owned.count==values.count,owned.allSatisfy({$0>0}),!owned.contains(id) else {
                throw WorkerFailure.invalid("Stale owned Figurine list.")
            }
            self.owner=owner;self.version=version;self.owned=owned;self.id=id;self.term=term
        }
        var valid: Bool {
            DemonicMahjongMatch.validOwner(owner) && Status.validChoice([id,term]) &&
                owned.count<=512 && owned.allSatisfy { $0>0 } && !owned.contains(id)
        }
        func admits(_ status: Status?) -> Bool {
            guard valid,let status,status.consistent,status.owner==owner,status.version==version,status.owned==owned,status.canAdd else { return false }
            return status.eligible?.contains([id,term]) == true
        }
        func confirms(_ status: Status?) -> Bool {
            guard let status,status.consistent,status.owner==owner,status.version != version else { return false }
            return status.owned==owned+[id]
        }
        func mutation() throws -> DemonicMahjongMutation {
            guard valid else { throw WorkerFailure.invalid("Invalid Figurine receipt context.") }
            return .init(method:"map_spirit_acquire",packet:Data(packet.utf8),proofContext:try JSONEncoder().encode(self),
                definiteRefusals:[-20:WorkerFailure("stale_action","demonicMahjong.issue.matchUnavailable")],
                admits:{ $0.runtimeReady && admits($0.mapSpirits) },decode:{ data in
                    guard let r=try? JSONDecoder().decode(NativeReceipt.self,from:data),
                          r.command=="map_spirit_acquire",r.owner==owner,r.selection==selection,
                          r.requested==id,r.actual==id,r.status.consistent,r.status.runtimeReady,confirms(r.status.mapSpirits) else { return nil }
                    return .init(status:r.status,proof:["owner":owner,"selection":selection,"requested":Int(id),"actual":Int(id)])
                })
        }
    }
    private struct NativeReceipt: Decodable {
        let command,owner,selection: String
        let requested,actual: Int32?
        let status: DemonicMahjongNativeStatus
    }
    struct ReplaceRequest: Codable {
        let owner: String
        let version: Int32
        let owned: [Int32]
        let index: Int
        let newId,term: Int32
        var oldId: Int32 { owned[index] }
        var selection: String { "\(version):\(index):\(oldId):\(newId):\(term):\(owned.count)" }
        var packet: String { "map_spirit_replace:\(owner):\(selection)" }
        init(_ params: BackendFields) throws {
            let keys:Set<String>=["mapSpiritOwner","mapSpiritVersion","mapSpiritOwned","instance"]
            guard Set(params.keys)==keys || Set(params.keys)==keys.union(["replacement"]),
                  case .string(let owner)=params["mapSpiritOwner"],DemonicMahjongMatch.validOwner(owner),
                  let raw=params["mapSpiritVersion"]?.number,let version=Int32(exactly:raw),
                  case .array(let values)=params["mapSpiritOwned"],values.count<=512,case .string(let subject)=params["instance"] else {
                throw WorkerFailure.invalid("Invalid Figurine replacement owner.")
            }
            let owned=values.compactMap { $0.number.flatMap(Int32.init(exactly:)) }
            let source=subject.split(separator:":",omittingEmptySubsequences:false)
            guard owned.count==values.count,source.count==3,Int32(source[0])==version,
                  let index=Int(source[1]),owned.indices.contains(index),Int32(source[2])==owned[index] else {
                throw WorkerFailure.invalid("Invalid native Figurine replacement.")
            }
            let newId:Int32,term:Int32
            if let replacement=params["replacement"] {
                guard case .string(let target)=replacement else { throw WorkerFailure.invalid("Invalid Figurine target.") }
                let choice=target.split(separator:":",omittingEmptySubsequences:false)
                guard choice.count==2,let id=Int32(choice[0]),let value=Int32(choice[1]),Status.validChoice([id,value]) else {
                    throw WorkerFailure.invalid("Invalid Figurine target.")
                }
                newId=id;term=value
            } else { newId=0;term = -1 }
            self.owner=owner;self.version=version;self.owned=owned;self.index=index;self.newId=newId;self.term=term
            guard valid else { throw WorkerFailure.invalid("Stale native Figurine replacement.") }
        }
        var valid: Bool {
            DemonicMahjongMatch.validOwner(owner) && owned.count<=512 && owned.allSatisfy{$0>0} &&
                owned.indices.contains(index) && (1..<10000).contains(oldId) &&
                owned.filter{$0==oldId}.count==1 && ((newId==0 && term == -1) ||
                    (Status.validChoice([newId,term]) && !owned.contains(newId)))
        }
        func admits(_ status: Status?) -> Bool {
            guard valid,let status,status.consistent,status.owner==owner,status.version==version,
                  status.owned==owned,status.canReplace==true else { return false }
            return newId==0 || status.eligible?.contains([newId,term])==true
        }
        func confirms(_ status: Status?) -> Bool {
            guard valid,let status,status.consistent,status.owner==owner,status.version != version else { return false }
            var expected=owned;expected.remove(at:index);if newId>0 { expected.append(newId) }
            return status.owned==expected
        }
        func mutation() throws -> DemonicMahjongMutation {
            guard valid else { throw WorkerFailure.invalid("Invalid Figurine replacement context.") }
            return .init(method:newId==0 ? "map_spirit_remove":"map_spirit_replace",
                packet:Data(packet.utf8),proofContext:try JSONEncoder().encode(self),
                definiteRefusals:[-20:WorkerFailure("stale_action","demonicMahjong.issue.matchUnavailable")],
                admits:{ $0.runtimeReady && admits($0.mapSpirits) },decode:{ data in
                    guard let r=try? JSONDecoder().decode(NativeReceipt.self,from:data),r.command=="map_spirit_replace",
                          r.owner==owner,r.selection==selection,r.requested==newId,r.actual==newId,
                          r.status.consistent,r.status.runtimeReady,confirms(r.status.mapSpirits) else { return nil }
                    return .init(status:r.status,proof:["owner":owner,"selection":selection,"requested":Int(newId),"actual":Int(newId)])
                },packetTimeout:8)
        }
    }
    static func project(_ state: inout WorkbenchState,status: Status?,writable: Bool,names: DemonicMahjongInventory.NameTerms) {
        let unavailable=WorkbenchState.Text("demonicMahjong.issue.matchUnavailable")
        guard state.connected,let status,status.consistent else {
            state.controls["acquireSpiritChoice"] = .init(issue:unavailable,choices:[])
            state.controls["acquireSpirit"] = .init(issue:unavailable)
            state.controls["replaceSpirit"] = .init(issue:unavailable)
            state.controls["spiritReplacement"] = .init(issue: unavailable)
            return
        }
        let terms=names.keys.filter { $0.hasPrefix("LingYong/Individual/") }.sorted()
        func labels(_ term: Int32) -> [String:String]? {
            guard terms.indices.contains(Int(term)),let labels=names[terms[Int(term)]],
                  let en=labels["en"],let zh=labels["zh-CN"],!en.isEmpty,!zh.isEmpty else { return nil }
            return ["en":en,"zh-CN":zh]
        }
        let choices: [WorkbenchState.Choice]=(status.eligible ?? []).compactMap { row in
            labels(row[1]).map { DemonicMahjongInventory.catalogChoice(id:"\(row[0]):\(row[1])",names:$0) }
        }
        let rows: [WorkbenchState.Choice] = status.ownedTerms?.enumerated().compactMap { index,term in
            labels(term).map { localized in
                DemonicMahjongInventory.catalogChoice(id:status.subject(index),names:localized.mapValues{"\(index+1) · \($0)"})
            }
        } ?? []
        state.controls["spiritInstance"] = .init(issue:rows.isEmpty ? unavailable:nil,choices:rows,
            selected:rows.first.map { .string($0.id) },selectionOwner:status.binding)
        let subjects=Set(rows.map(\.id))
        var variants=[String: WorkbenchState.InputVariant]()
        var replaceSubjects=[String](),removeSubjects=[String]()
        for index in status.owned.indices {
            let id=status.owned[index],subject=status.subject(index)
            guard subjects.contains(subject),(1..<10000).contains(id),status.owned.filter({$0==id}).count==1 else { continue }
            removeSubjects.append(subject)
            variants[subject] = .init(selected:choices.first.map { .string($0.id) },choices:choices,issue:choices.isEmpty ? unavailable:nil)
            if !choices.isEmpty { replaceSubjects.append(subject) }
        }
        let removeBinding=writable && status.canReplace==true && !removeSubjects.isEmpty ? status.binding:nil
        state.controls["removeSpirit"] = .init(issue:removeBinding==nil ? unavailable:nil,binding:removeBinding,
            allowedSubjects:removeBinding==nil ? []:removeSubjects)
        let replaceBinding=writable && status.canReplace==true && !replaceSubjects.isEmpty ? status.binding:nil
        state.controls["spiritReplacement"] = .init(issue:variants.isEmpty ? unavailable:nil,variants:variants)
        state.controls["replaceSpirit"] = .init(issue:replaceBinding==nil ? unavailable:nil,binding:replaceBinding,
            allowedSubjects:replaceBinding==nil ? []:replaceSubjects)
        let binding=writable && status.canAdd && !choices.isEmpty ? status.binding:nil
        state.controls["acquireSpiritChoice"] = .init(issue:choices.isEmpty ? unavailable:nil,choices:choices,
            selected:choices.first.map { .string($0.id) },selectionOwner:status.binding)
        state.controls["acquireSpirit"] = .init(issue:binding==nil ? unavailable:nil,binding:binding)
    }
}
