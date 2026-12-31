import Foundation

enum DemonicMahjongTalents {
    static let ordinaryIDs:Set<Int32>=[10,100,110,121,122,130,150,160,200,210,211,212,220,230,240,250,300,311,320]
    struct Row:Codable {
        let id,level,maximum,cost:Int32
        let prices:[Int32]
        var consistent:Bool{
            ordinaryIDs.contains(id) && maximum>0 && maximum<=16 && Int(maximum)==prices.count &&
                level>=0 && level<=maximum && prices.allSatisfy{$0>=0} &&
                prices.reduce(Int64(0)){$0+Int64($1)}<=Int64(Int32.max) &&
                Int64(cost)==prices.prefix(Int(level)).reduce(Int64(0)){$0+Int64($1)}
        }
    }
    static func consistent(_ rows:[Row])->Bool{
        rows.count<=32 && rows.allSatisfy(\.consistent) && zip(rows,rows.dropFirst()).allSatisfy{$0.id<$1.id}
    }
    struct Request {
        let owner:String
        let roster:[Int32]
        let id,target:Int32
        let unlock:Bool
        var method:String{unlock ? "unlock_talent":"set_talent_level"}
        var rosterString:String{roster.map(String.init).joined(separator:",")}
        var packet:String{"talent:\(owner):\(id):\(target):\(unlock ? 1:0):\(rosterString)"}
        init(method:String,params:BackendFields)throws{
            let unlock=method=="unlock_talent"
            guard unlock||method=="set_talent_level",
                  Set(params.keys)==Set(unlock ? ["profileOwner","talentRoster","talent"]:["profileOwner","talentRoster","talent","level"]),
                  case .string(let owner)=params["profileOwner"],DemonicMahjongProgression.validToken(owner),
                  case .string(let csv)=params["talentRoster"],
                  case .string(let selection)=params["talent"],let id=Int32(selection),String(id)==selection
            else{throw WorkerFailure.invalid("Invalid current ordinary talent selection")}
            let parts=csv.split(separator:",",omittingEmptySubsequences:false)
            let roster=parts.compactMap{Int32($0)}
            guard roster.count==parts.count,!roster.isEmpty,roster.count<=32,roster.contains(id),
                  roster.allSatisfy({ordinaryIDs.contains($0)}),zip(roster,roster.dropFirst()).allSatisfy({$0<$1}),
                  roster.map(String.init).joined(separator:",")==csv else{throw WorkerFailure.invalid("Invalid current ordinary talent selection")}
            var target:Int32=1
            if !unlock{
                guard let input=params["level"]?.number,let level=Int32(exactly:input),(0...16).contains(level)
                else{throw WorkerFailure.invalid("Invalid talent level")}
                target=level
            }
            self.owner=owner;self.roster=roster;self.id=id;self.target=target;self.unlock=unlock
        }
        func admits(owner:String?,rows:[Row]?)->Bool{
            guard owner?.utf8.elementsEqual(self.owner.utf8)==true,let rows,DemonicMahjongTalents.consistent(rows),
                  rows.map(\.id)==roster,let row=rows.first(where:{$0.id==id})else{return false}
            return target<=row.maximum
        }
        func confirms(command:String,echoedOwner:String,echoedID:String,requested:Int32,actual:Int32?,
                      statusOwner:String?,rows:[Row]?)->Bool{
            guard command==(unlock ? "talent_unlock":"talent_level"),echoedOwner==owner,echoedID==String(id),
                  requested==target,let actual,admits(owner:statusOwner,rows:rows),
                  let row=rows?.first(where:{$0.id==id}),row.level==actual else{return false}
            return unlock ? actual>=1 : actual==target
        }
    }

    static func project(_ state:inout WorkbenchState,owner:String?,rows:[Row]?,writable:Bool){
        let unavailable=WorkbenchState.Text(state.connected ? "demonicMahjong.issue.profileUnavailable" : "demonicMahjong.issue.notConnected")
        guard state.connected,let owner,DemonicMahjongProgression.validToken(owner),let rows,consistent(rows),!rows.isEmpty else{
            let browse: [WorkbenchState.Choice] = state.connected ? [] : ordinaryIDs.sorted().compactMap { id in
                let names = Dictionary(uniqueKeysWithValues: ["zh-CN", "en"].map { language in
                    (language, BackendFiles.localizedText("demonicMahjong.saveEditor.talent." + String(id), language))
                })
                return DemonicMahjongInventory.browseChoice(id: "talent:\(id)", names: names)
            }
            state.controls["talentSubject"] = .init(issue: browse.isEmpty ? unavailable : nil, choices: browse)
            for id in ["talentLevel","unlockTalent","setTalentLevel"]{state.controls[id] = .init(issue:unavailable)}
            return
        }
        let binding:BackendFields=["profileOwner":.string(owner),"talentRoster":.string(rows.map{String($0.id)}.joined(separator:","))]
        let choices=rows.map{ row -> WorkbenchState.Choice in
            let names=Dictionary(uniqueKeysWithValues:["zh-CN","en"].map{ language in
                (language,BackendFiles.localizedText("demonicMahjong.saveEditor.talent."+String(row.id),language))
            })
            let detail: [WorkbenchState.Text] = row.level == 0
                ? [.init("demonicMahjong.choice.locked")]
                : [.init("demonicMahjong.choice.talentLevel", arguments: [String(row.level), String(row.maximum)])]
            return .init(id:String(row.id),names:names,detail:detail)
        }
        let initial = rows.first { $0.level < $0.maximum }?.id ?? rows[0].id
        state.controls["talentSubject"] = .init(choices:choices,selected:.string(String(initial)),selectionOwner:binding)
        var levelVariants: [String: WorkbenchState.InputVariant] = [:]
        var unlockSubjects: [String] = [], unlockActions: [String: WorkbenchState.SubjectAction] = [:]
        var levelSubjects: [String] = []
        for row in rows {
            let id = String(row.id)
            if row.level == 0 {
                levelVariants[id] = .init(omitted: true)
                if writable { unlockSubjects.append(id) }
            } else {
                levelVariants[id] = .init(value:.integer(Int64(row.level)),minimum:.integer(0),
                                          ceiling:.integer(Int64(row.maximum)),inputEnabled:writable)
                unlockActions[id] = .init(hidden: true)
                if writable { levelSubjects.append(id) }
            }
        }
        state.controls["talentLevel"] = .init(variants: levelVariants)
        state.controls["unlockTalent"] = .init(issue: writable ? nil : unavailable, binding: writable ? binding : nil,
                                               allowedSubjects: unlockSubjects,
                                               subjectActions: unlockActions.isEmpty ? nil : unlockActions)
        state.controls["setTalentLevel"] = .init(issue: writable ? nil : unavailable, binding: writable ? binding : nil,
                                                 allowedSubjects: levelSubjects)
    }
}
