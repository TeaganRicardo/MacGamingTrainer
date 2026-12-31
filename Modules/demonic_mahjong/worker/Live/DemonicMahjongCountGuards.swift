import Foundation

enum DemonicMahjongCountGuards {
    private static let releaseOwner=String(repeating:"0",count:32)
    enum Kind:String,Codable,CaseIterable {
        case draws,wins
        var control:String {self == .draws ? "infiniteDraws":"infiniteWinSlots"}
        func available(_ s:DemonicMahjongNativeStatus)->Bool? {self == .draws ? s.drawGuardAvailable:s.winGuardAvailable}
        func enabled(_ s:DemonicMahjongNativeStatus)->Bool? {self == .draws ? s.drawGuardEnabled:s.winGuardEnabled}
        func active(_ s:DemonicMahjongNativeStatus)->Bool? {self == .draws ? s.drawGuard:s.winGuard}
        func owner(_ s:DemonicMahjongNativeStatus)->String? {self == .draws ? s.drawGuardOwner:s.winGuardOwner}
        func consistent(_ s:DemonicMahjongNativeStatus)->Bool {
            guard let available=available(s),let enabled=enabled(s),
                  available == (owner(s).map(DemonicMahjongMatch.validOwner) ?? false) else {return false}
            if available {
                guard let match=s.match,match.consistent,
                      owner(s) == (self == .draws ? match.drawOwner:match.winOwner) else{return false}
            }
            if active(s)==true{return available && enabled}
            return active(s)==nil || available
        }
    }
    struct Request:Codable {
        let counter:Kind
        let owner:String
        let locked:Bool
        init(_ params:BackendFields)throws {
            guard Set(params.keys)==["counter","countGuardOwner","locked"],
                  case .string(let id)=params["counter"],let counter=Kind(rawValue:id),
                  case .string(let owner)=params["countGuardOwner"],DemonicMahjongMatch.validOwner(owner),
                  case .bool(let locked)=params["locked"],!locked || owner != releaseOwner else{
                throw WorkerFailure.invalid("Invalid match counter lock request.")
            }
            self.counter=counter;self.owner=owner;self.locked=locked
        }
        private var valid:Bool {DemonicMahjongMatch.validOwner(owner) && (!locked || owner != releaseOwner)}
        private func admits(_ status:DemonicMahjongNativeStatus)->Bool {
            guard status.runtimeReady,counter.consistent(status) else{return false}
            return !locked || (counter.available(status)==true && counter.owner(status)==owner)
        }
        private struct NativeReceipt:Decodable {
            let command,owner:String
            let counter:Kind
            let requested:Int
            let actual:Int?
            let status:DemonicMahjongNativeStatus
        }
        private func decode(_ data:Data)->DemonicMahjongMutation.Receipt? {
            let expected=locked ? 1:0
            guard let proof=try? JSONDecoder().decode(NativeReceipt.self,from:data),
                  proof.command=="match_count_guard",proof.owner==owner,proof.counter==counter,
                  proof.requested==expected,proof.actual==expected,proof.status.consistent,
                  admits(proof.status),counter.enabled(proof.status)==locked else{return nil}
            if locked{guard counter.active(proof.status)==true else{return nil}}
            else{guard counter.active(proof.status) != true else{return nil}}
            return .init(status:proof.status,proof:["command":proof.command,"owner":owner,"counter":counter.rawValue,
                "requested":expected,"actual":expected])
        }
        func mutation()throws->DemonicMahjongMutation {
            guard valid else{throw WorkerFailure.invalid("Invalid match counter lock identity.")}
            return .init(method:"set_match_count_guard",
                packet:Data("match_count_guard:\(owner):\(counter.rawValue):\(locked ? 1:0)".utf8),
                proofContext:try JSONEncoder().encode(self),
                definiteRefusals:[-20:WorkerFailure("stale_action","demonicMahjong.issue.matchUnavailable")],admits:admits,decode:decode)
        }
    }
    static func recover(method:String,proofContext:Data)throws->DemonicMahjongMutation? {
        guard method=="set_match_count_guard" else{return nil}
        return try JSONDecoder().decode(Request.self,from:proofContext).mutation()
    }
    static func project(_ state:inout WorkbenchState,status:DemonicMahjongNativeStatus?,writable:Bool) {
        let unavailable = WorkbenchState.Text(state.connected ? "demonicMahjong.issue.matchOnly" : "demonicMahjong.issue.notConnected")
        for kind in Kind.allCases {
            guard state.connected,let status,kind.consistent(status),let enabled=kind.enabled(status) else{
                state.controls[kind.control] = .init(issue:unavailable);continue
            }
            let owner=kind.available(status)==true ? kind.owner(status):enabled ? releaseOwner:nil
            let admitted=writable && owner != nil
            let active=kind.active(status)
            state.controls[kind.control] = .init(value:.bool(enabled),active:active,
                issue:admitted ? nil:unavailable,
                binding:admitted ? ["countGuardOwner":.string(owner!)]:nil,dormant:enabled && active != true)
        }
    }
}
