import Foundation

enum DemonicMahjongScoreEffects {
    private static let releaseOwner = String(repeating: "0", count: 32)
    enum Kind: String, Codable, CaseIterable {
        case final, opponent, base, fan, ordinary, independent
        var count: Bool { self == .base || self == .fan }
        var neutral: Int { count ? -1 : self == .opponent ? 0 : 100 }
        var control: String {
            switch self {
            case .final: "finalScoreMultiplier"
            case .opponent: "opponentNoScore"
            case .base: "baseScore"
            case .fan: "fanCount"
            case .ordinary: "scoreMultiplier"
            case .independent: "independentMultiplier"
            }
        }
        func valid(_ points: Int) -> Bool {
            if count { return (-1...1_000_000_000_000_000).contains(points) }
            if self == .opponent { return (0...1).contains(points) }
            return (0...1000).contains(points)
        }
        func points(_ status: DemonicMahjongNativeStatus) -> Int? {
            switch self {
            case .final: status.finalScorePoints
            case .opponent: status.opponentScoreGuardEnabled.map { $0 ? 1 : 0 }
            case .base: status.baseScoreAvailable.map { _ in status.baseScoreTarget ?? -1 }
            case .fan: status.fanCountAvailable.map { _ in status.fanCountTarget ?? -1 }
            case .ordinary: status.ordinaryScorePoints
            case .independent: status.independentScorePoints
            }
        }
        func available(_ status: DemonicMahjongNativeStatus) -> Bool? {
            switch self {
            case .final: status.finalScoreAvailable
            case .opponent: status.opponentScoreGuardAvailable
            case .base: status.baseScoreAvailable
            case .fan: status.fanCountAvailable
            case .ordinary: status.ordinaryScoreAvailable
            case .independent: status.independentScoreAvailable
            }
        }
        func active(_ status: DemonicMahjongNativeStatus) -> Bool? {
            switch self {
            case .final: status.finalScoreActive
            case .opponent: status.opponentScoreGuard
            case .base: status.baseScoreActive
            case .fan: status.fanCountActive
            case .ordinary: status.ordinaryScoreActive
            case .independent: status.independentScoreActive
            }
        }
        func consistent(_ status: DemonicMahjongNativeStatus) -> Bool {
            guard let points = points(status), valid(points), let available = available(status) else { return false }
            if available {
                guard let owner = status.scoreEffectOwner, DemonicMahjongMatch.validOwner(owner),
                      status.match?.consistent == true, status.match?.scoreOwner == owner else { return false }
            }
            if let active = active(status) { return available && active == (points != neutral) }
            return true
        }
    }
    struct Request: Codable {
        let kind: Kind
        let owner: String
        let points: Int

        init(_ params: BackendFields) throws {
            guard case .string(let selector) = params["effect"], let kind = Kind(rawValue: selector),
                  case .string(let owner) = params["scoreEffectOwner"], DemonicMahjongMatch.validOwner(owner) else {
                throw WorkerFailure.invalid("Invalid score effect owner.")
            }
            let points: Int
            switch kind {
            case .final, .ordinary, .independent:
                guard Set(params.keys) == ["effect", "scoreEffectOwner", "value"],
                      let raw = params["value"]?.number, raw.isFinite,
                      let exact = Int(exactly: (raw * 100).rounded()), Double(exact) / 100 == raw else {
                    throw WorkerFailure.invalid("Invalid final score factor.")
                }
                points = exact
            case .base, .fan:
                guard Set(params.keys) == ["effect", "scoreEffectOwner", "value"],
                      let raw = params["value"]?.number, let exact = Int(exactly: raw), exact >= 0 else {
                    throw WorkerFailure.invalid("Invalid score component.")
                }
                points = exact
            case .opponent:
                guard Set(params.keys) == ["effect", "scoreEffectOwner", "enabled"],
                      case .bool(let enabled) = params["enabled"] else {
                    throw WorkerFailure.invalid("Invalid opponent score guard.")
                }
                points = enabled ? 1 : 0
            }
            self.kind = kind; self.owner = owner; self.points = points
            guard valid else { throw WorkerFailure.invalid("Invalid score effect target.") }
        }
        private var valid: Bool {
            points >= 0 && kind.valid(points) && DemonicMahjongMatch.validOwner(owner) && (points == kind.neutral || owner != releaseOwner)
        }
        private func admits(_ status: DemonicMahjongNativeStatus) -> Bool {
            guard status.runtimeReady, kind.consistent(status) else { return false }
            return points == kind.neutral || (kind.available(status) == true && status.scoreEffectOwner == owner)
        }
        private struct NativeReceipt: Decodable {
            let command, owner: String
            let effect: Kind
            let requested: Int
            let actual: Int?
            let status: DemonicMahjongNativeStatus
        }
        private func decode(_ data: Data) -> DemonicMahjongMutation.Receipt? {
            guard let receipt = try? JSONDecoder().decode(NativeReceipt.self, from: data),
                  receipt.command == "score_effect", receipt.owner == owner, receipt.effect == kind,
                  receipt.requested == points, receipt.actual == points, receipt.status.consistent,
                  admits(receipt.status), kind.points(receipt.status) == points else { return nil }
            if points == kind.neutral {
                guard kind.active(receipt.status) != true else { return nil }
            } else {
                guard kind.active(receipt.status) == true else { return nil }
            }
            return .init(status: receipt.status, proof: [
                "command": receipt.command, "owner": owner, "effect": kind.rawValue,
                "requested": points, "actual": points
            ])
        }
        func mutation() throws -> DemonicMahjongMutation {
            guard valid else { throw WorkerFailure.invalid("Invalid score effect receipt identity.") }
            return .init(method: "set_score_effect",
                packet: Data("score_effect:\(owner):\(kind.rawValue):\(points)".utf8),
                proofContext: try JSONEncoder().encode(self),
                definiteRefusals: [-20: WorkerFailure("stale_action", "demonicMahjong.issue.matchUnavailable")],
                admits: admits, decode: decode)
        }
    }
    struct LockRequest: Codable {
        let kind: Kind
        let owner: String
        let locked: Bool
        init(_ params: BackendFields) throws {
            guard Set(params.keys) == ["effect","scoreEffectOwner","locked"],
                  case .string(let effect) = params["effect"], let kind=Kind(rawValue:effect),kind.count,
                  case .string(let owner) = params["scoreEffectOwner"],DemonicMahjongMatch.validOwner(owner),
                  case .bool(let locked) = params["locked"],!locked || owner != releaseOwner else {
                throw WorkerFailure.invalid("Invalid scoring lock request.")
            }
            self.kind=kind;self.owner=owner;self.locked=locked
        }
        private var valid:Bool {kind.count && DemonicMahjongMatch.validOwner(owner) && (!locked || owner != releaseOwner)}
        private func admits(_ status:DemonicMahjongNativeStatus)->Bool {
            guard status.runtimeReady,kind.consistent(status) else{return false}
            return !locked || (kind.available(status)==true && status.scoreEffectOwner==owner && kind.points(status).map{$0>=0}==true)
        }
        private struct NativeReceipt:Decodable {
            let command,owner:String
            let effect:Kind
            let requested:Int
            let actual:Int?
            let status:DemonicMahjongNativeStatus
        }
        private func decode(_ data:Data)->DemonicMahjongMutation.Receipt? {
            let target=locked ? 1:0
            guard let proof=try? JSONDecoder().decode(NativeReceipt.self,from:data),
                  proof.command=="score_lock",proof.owner==owner,proof.effect==kind,
                  proof.requested==target,proof.actual==target,proof.status.consistent,admits(proof.status) else{return nil}
            if locked {
                guard kind.active(proof.status)==true else{return nil}
            }else{
                guard kind.points(proof.status)==kind.neutral,kind.active(proof.status) != true else{return nil}
            }
            return .init(status:proof.status,proof:["command":proof.command,"owner":owner,"effect":kind.rawValue,
                "requested":target,"actual":target])
        }
        func mutation()throws->DemonicMahjongMutation {
            guard valid else{throw WorkerFailure.invalid("Invalid score lock identity.")}
            return .init(method:"set_score_lock",packet:Data("score_lock:\(owner):\(kind.rawValue):\(locked ? 1:0)".utf8),
                proofContext:try JSONEncoder().encode(self),
                definiteRefusals:[-20:WorkerFailure("stale_action","demonicMahjong.issue.matchUnavailable")],admits:admits,decode:decode)
        }
    }
    static func recover(method: String, proofContext: Data) throws -> DemonicMahjongMutation? {
        switch method {
        case "set_score_effect":return try JSONDecoder().decode(Request.self,from:proofContext).mutation()
        case "set_score_lock":return try JSONDecoder().decode(LockRequest.self,from:proofContext).mutation()
        default:return nil
        }
    }
    private static func ownerUUID(_ owner: String) -> UUID? {
        guard DemonicMahjongMatch.validOwner(owner) else { return nil }
        let raw = Array(owner)
        let separated = [String(raw[0..<8]),String(raw[8..<12]),String(raw[12..<16]),
                         String(raw[16..<20]),String(raw[20..<32])].joined(separator:"-")
        return UUID(uuidString: separated)
    }
    static func project(_ state: inout WorkbenchState, status: DemonicMahjongNativeStatus?, writable: Bool) {
        for kind in Kind.allCases {
            guard state.connected, let status, kind.consistent(status), let points = kind.points(status) else {
                state.controls[kind.control] = .init(issue: .init("demonicMahjong.issue.matchUnavailable"))
                if kind.count {state.controls[kind.control+"Lock"] = .init(issue:.init("demonicMahjong.issue.matchUnavailable"))}
                continue
            }
            let actual = kind.active(status), enabled = points != kind.neutral
            let owner = kind.available(status) == true ? status.scoreEffectOwner : enabled && !kind.count ? releaseOwner : nil
            let admitted = writable && owner != nil
            let binding = admitted ? ["scoreEffectOwner": BackendValue.string(owner!)] : nil
            if kind.count {
                let lockOwner = kind.available(status)==true ? status.scoreEffectOwner : enabled ? releaseOwner : nil
                let lockReady=writable && lockOwner != nil
                let lockBinding:BackendFields?=lockReady ? ["scoreEffectOwner":.string(lockOwner!)] : nil
                let grant=(!enabled && lockReady) ? lockOwner.flatMap(ownerUUID).map{WorkbenchState.PreEntry(token:$0,phase:.eligibleOwner)} : nil
                state.controls[kind.control+"Lock"] = .init(value:.bool(enabled),active:actual,
                    issue:lockReady ? nil:.init("demonicMahjong.issue.matchUnavailable"),binding:lockBinding,
                    dormant:enabled && actual != true,preEntry:grant)
                // The native score component has no fixed number until an
                // actual override is requested. Reuse Core's exact bound-
                // owner unset-setting path; never publish a guessed zero.
                if !enabled, admitted, let owner, let uuid = ownerUUID(owner) {
                    state.controls[kind.control] = .init(value: .null, binding: binding,
                        readback: .init(kind: .setting), preEntry: .init(token: uuid, phase: .eligibleOwner))
                } else {
                    let value: BackendValue? = enabled ? .integer(Int64(points)) : nil
                    state.controls[kind.control] = .init(value: value,
                        issue: admitted ? nil : .init("demonicMahjong.issue.matchUnavailable"), binding: binding,
                        readback: .init(kind: .configured, value: actual == true ? value : nil))
                }
            } else if kind != .opponent {
                let factor = BackendValue(number: Double(points) / 100)
                state.controls[kind.control] = .init(value: factor,
                    issue: admitted ? nil : .init("demonicMahjong.issue.matchUnavailable"), binding: binding,
                    readback: .init(kind: .configured, value: actual == true || (actual == false && !enabled) ? factor : nil))
            } else {
                state.controls[kind.control] = .init(value: .bool(enabled), active: actual,
                    issue: admitted ? nil : .init("demonicMahjong.issue.matchUnavailable"), binding: binding,
                    dormant: enabled && actual != true)
            }
        }
    }
}
