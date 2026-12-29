import Foundation

enum DemonicMahjongMapOfferings {
    struct Status: Decodable {
        let owner: String
        let version: Int32
        let owned: [[Int32]]
        let removable: [Int]
        let eligible: [[Int32]]?
        let canAdd: Bool
        static func validItem(_ row:[Int32])->Bool { row.count==2 && row[0]>0 && row[1]>=0 }
        var consistent: Bool {
            DemonicMahjongMatch.validOwner(owner) && owned.count<=512 && owned.allSatisfy(Self.validItem) &&
                Set(removable).count == removable.count && removable.allSatisfy { owned.indices.contains($0) } &&
                (eligible.map { $0.count<=1024 && $0.allSatisfy(Self.validItem) && Set($0).count==$0.count } ?? true)
        }
        var binding: BackendFields {
            ["mapOfferingOwner":.string(owner),"mapOfferingVersion":.integer(Int64(version)),
             "mapOfferingOwned":.array(owned.map { .array($0.map { .integer(Int64($0)) }) })]
        }
        func subject(_ index:Int)->String { "\(version):\(index):\(owned[index][0]):\(owned[index][1])" }
    }
    enum Operation:String,Codable { case add,remove,replace }
    struct Request: Codable {
        let operation:Operation
        let owner:String
        let version:Int32
        let owned:[[Int32]]
        let index:Int
        let newId,newLevel:Int32
        var oldId:Int32 { index>=0 ? owned[index][0]:0 }
        var oldLevel:Int32 { index>=0 ? owned[index][1]:0 }
        var selection:String {"\(version):\(index):\(oldId):\(oldLevel):\(newId):\(newLevel):\(owned.count)"}
        var packet:String {"map_offering:\(owner):\(selection)"}
        init(_ params:BackendFields)throws {
            guard case .string(let text)=params["operation"],let operation=Operation(rawValue:text),
                  case .string(let owner)=params["mapOfferingOwner"],DemonicMahjongMatch.validOwner(owner),
                  let v=params["mapOfferingVersion"]?.number,let version=Int32(exactly:v),
                  case .array(let values)=params["mapOfferingOwned"],values.count<=512 else {
                throw WorkerFailure.invalid("Invalid map Tribute owner.")
            }
            let owned=values.compactMap { value -> [Int32]? in
                guard case .array(let row)=value else {return nil}
                let result=row.compactMap{$0.number.flatMap(Int32.init(exactly:))}
                return result.count==row.count && Status.validItem(result) ? result:nil
            }
            let keys:Set<String>=["operation","mapOfferingOwner","mapOfferingVersion","mapOfferingOwned"]
            guard owned.count==values.count else {throw WorkerFailure.invalid("Invalid owned Tribute list.")}
            let index:Int
            if operation == .add {
                guard Set(params.keys)==keys.union(["id"]) else {throw WorkerFailure.invalid("Invalid Tribute acquisition.")}
                index = -1
            } else {
                guard Set(params.keys)==keys.union(operation == .replace ? ["instance","replacement"]:["instance"]),
                      case .string(let selection)=params["instance"] else {throw WorkerFailure.invalid("Invalid Tribute selection.")}
                let fields=selection.split(separator:":",omittingEmptySubsequences:false)
                guard fields.count==4,Int32(fields[0])==version,let row=Int(fields[1]),owned.indices.contains(row),
                      Int32(fields[2])==owned[row][0],Int32(fields[3])==owned[row][1] else {
                    throw WorkerFailure.invalid("Stale Tribute selection.")
                }
                index=row
            }
            let newId:Int32,newLevel:Int32
            if operation == .remove {newId=0;newLevel=0}
            else {
                guard case .string(let text)=params[operation == .add ? "id":"replacement"] else {throw WorkerFailure.invalid("Invalid Tribute target.")}
                let fields=text.split(separator:":",omittingEmptySubsequences:false)
                guard fields.count==2,let id=Int32(fields[0]),let level=Int32(fields[1]),Status.validItem([id,level]),
                      index<0 || owned[index] != [id,level] else {throw WorkerFailure.invalid("Invalid Tribute target.")}
                newId=id;newLevel=level
            }
            self.operation=operation;self.owner=owner;self.version=version;self.owned=owned;self.index=index;self.newId=newId;self.newLevel=newLevel
        }
        var valid:Bool {
            DemonicMahjongMatch.validOwner(owner) && owned.count<=512 && owned.allSatisfy(Status.validItem) &&
            (operation == .add ? index == -1 && Status.validItem([newId,newLevel]):
              owned.indices.contains(index) && (operation == .remove ? newId==0 && newLevel==0:
                  Status.validItem([newId,newLevel]) && owned[index] != [newId,newLevel]))
        }
        func admits(_ status:Status?)->Bool {
            guard valid,let status,status.consistent,status.owner==owner,status.version==version,status.owned==owned else {return false}
            if operation == .add ? !status.canAdd : !status.removable.contains(index) {return false}
            return newId==0 || status.eligible?.contains([newId,newLevel])==true
        }
        func confirms(_ status:Status?)->Bool {
            guard valid,let status,status.consistent,status.owner==owner,status.version != version else {return false}
            var expected=owned
            if index>=0 {expected.remove(at:index)}
            if newId>0 {expected.append([newId,newLevel])}
            return expected==status.owned
        }
        private struct NativeReceipt:Decodable {
            let command,owner,selection:String
            let requested,actual:Int32?
            let status:DemonicMahjongNativeStatus
        }
        func mutation()throws->DemonicMahjongMutation {
            guard valid else {throw WorkerFailure.invalid("Invalid Tribute recovery context.")}
            return .init(method:"map_offering",packet:Data(packet.utf8),proofContext:try JSONEncoder().encode(self),
                         definiteRefusals:[-20:WorkerFailure("stale_action","demonicMahjong.issue.matchUnavailable")],
                         admits:{$0.runtimeReady && admits($0.mapOfferings)},decode:{ data in
                guard let r=try? JSONDecoder().decode(NativeReceipt.self,from:data),r.command=="map_offering",r.owner==owner,
                      r.selection==selection,r.requested==newId,r.actual==newId,r.status.consistent,r.status.runtimeReady,
                      confirms(r.status.mapOfferings) else {return nil}
                return .init(status:r.status,proof:["owner":owner,"selection":selection,"requested":Int(newId),"actual":Int(newId)])
            })
        }
    }
    static func project(_ state:inout WorkbenchState,status:Status?,writable:Bool,names:DemonicMahjongInventory.NameTerms,
                        catalog:DemonicMahjongSavedInventory.Catalog) {
        let unavailable=WorkbenchState.Text("demonicMahjong.issue.matchUnavailable")
        guard state.connected,let status,status.consistent else {
            let available = catalog.offeringLevels.keys.sorted().flatMap { id -> [WorkbenchState.Choice] in
                (catalog.offeringLevels[id] ?? []).enumerated().compactMap { level,term in
                    names[term].flatMap{DemonicMahjongInventory.browseChoice(id:"\(id):\(level)",names:$0)}
                }
            }
            state.controls["acquireOfferingChoice"] = .init(issue:available.isEmpty ? unavailable:nil,choices:available)
            state.controls["acquireOffering"] = .init(issue:unavailable)
            state.controls["replaceOffering"] = .init(issue:unavailable)
            state.controls["offeringReplacement"] = .init(issue:unavailable)
            state.controls["removeOffering"] = .init(issue:unavailable)
            return
        }
        func labels(_ row:[Int32],index:Int?=nil)->[String:String]? {
            guard let terms=catalog.offeringLevels[String(row[0])],terms.indices.contains(Int(row[1])),
                  let localized=names[terms[Int(row[1])]],let en=localized["en"],let zh=localized["zh-CN"],
                  !en.isEmpty,!zh.isEmpty else {return nil}
            guard let index else {return ["en":en,"zh-CN":zh]}
            return ["en":"\(index+1) · \(en)","zh-CN":"\(index+1) · \(zh)"]
        }
        let rows:[WorkbenchState.Choice]=status.owned.indices.compactMap { index in
            labels(status.owned[index],index:index).map{DemonicMahjongInventory.catalogChoice(id:status.subject(index),names:$0)}
        }
        let choices:[WorkbenchState.Choice]=(status.eligible ?? []).compactMap { row in
            labels(row).map{DemonicMahjongInventory.catalogChoice(id:"\(row[0]):\(row[1])",names:$0)}
        }
        let binding=status.binding
        state.controls["offeringInstance"] = .init(issue:rows.isEmpty ? unavailable:nil,choices:rows,
            selected:rows.first.map{.string($0.id)},selectionOwner:binding)
        let removable = Set(status.removable.map(status.subject))
        let removeSubjects = rows.map(\.id).filter(removable.contains)
        let removeBinding=writable && !removeSubjects.isEmpty ? binding:nil
        state.controls["removeOffering"] = .init(issue:removeBinding==nil ? unavailable:nil,binding:removeBinding,
            allowedSubjects:removeBinding==nil ? []:removeSubjects)
        var variants=[String:WorkbenchState.InputVariant](), subjects=[String]()
        let known=Set(rows.map(\.id))
        for index in status.owned.indices {
            let subject=status.subject(index),row=status.owned[index]
            guard known.contains(subject),removable.contains(subject) else {continue}
            let options=choices.filter{$0.id != "\(row[0]):\(row[1])"}
            variants[subject] = .init(selected:options.first.map{.string($0.id)},choices:options,issue:options.isEmpty ? unavailable:nil)
            if !options.isEmpty {subjects.append(subject)}
        }
        let replaceBinding=writable && !subjects.isEmpty ? binding:nil
        state.controls["offeringReplacement"] = .init(issue:variants.isEmpty ? unavailable:nil,variants:variants)
        state.controls["replaceOffering"] = .init(issue:replaceBinding==nil ? unavailable:nil,binding:replaceBinding,
            allowedSubjects:replaceBinding==nil ? []:subjects)
        let addBinding=writable && status.canAdd && !choices.isEmpty ? binding:nil
        state.controls["acquireOfferingChoice"] = .init(issue:choices.isEmpty ? unavailable:nil,choices:choices,
            selected:choices.first.map{.string($0.id)},selectionOwner:binding)
        state.controls["acquireOffering"] = .init(issue:addBinding==nil ? unavailable:nil,binding:addBinding)
    }
}
