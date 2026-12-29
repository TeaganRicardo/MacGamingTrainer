import Foundation

enum DemonicMahjongScoreEffects {
    private static let releaseOwner = String(repeating: "0", count: 32)
    enum Kind: String, Codable, CaseIterable {
        case final, opponent
        var neutral: Int { self == .final ? 100 : 0 }
        var control: String { self == .final ? "finalScoreMultiplier" : "opponentNoScore" }
        func valid(_ points: Int) -> Bool { self == .final ? (0...1000).contains(points) : (0...1).contains(points) }
        func points(_ status: DemonicMahjongNativeStatus) -> Int? {
            self == .final ? status.finalScorePoints : status.opponentScoreGuardEnabled.map { $0 ? 1 : 0 }
        }
        func available(_ status: DemonicMahjongNativeStatus) -> Bool? {
            self == .final ? status.finalScoreAvailable : status.opponentScoreGuardAvailable
        }
        func active(_ status: DemonicMahjongNativeStatus) -> Bool? {
            self == .final ? status.finalScoreActive : status.opponentScoreGuard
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
            case .final:
                guard Set(params.keys) == ["effect", "scoreEffectOwner", "value"],
                      let raw = params["value"]?.number, raw.isFinite,
                      let exact = Int(exactly: (raw * 100).rounded()), Double(exact) / 100 == raw else {
                    throw WorkerFailure.invalid("Invalid final score factor.")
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
            kind.valid(points) && DemonicMahjongMatch.validOwner(owner) && (points == kind.neutral || owner != releaseOwner)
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
    static func recover(method: String, proofContext: Data) throws -> DemonicMahjongMutation? {
        guard method == "set_score_effect" else { return nil }
        return try JSONDecoder().decode(Request.self, from: proofContext).mutation()
    }
    static func project(_ state: inout WorkbenchState, status: DemonicMahjongNativeStatus?, writable: Bool) {
        for kind in Kind.allCases {
            guard state.connected, let status, kind.consistent(status), let points = kind.points(status) else {
                state.controls[kind.control] = .init(issue: .init("demonicMahjong.issue.matchUnavailable"))
                continue
            }
            let actual = kind.active(status), enabled = points != kind.neutral
            let owner = kind.available(status) == true ? status.scoreEffectOwner : enabled ? releaseOwner : nil
            let admitted = writable && owner != nil
            let binding = admitted ? ["scoreEffectOwner": BackendValue.string(owner!)] : nil
            if kind == .final {
                let factor = BackendValue(number: Double(points) / 100)
                state.controls[kind.control] = .init(value: factor, issue: admitted ? nil : .init("demonicMahjong.issue.matchUnavailable"), binding: binding,
                    readback: .init(kind: .configured, value: actual == true || (actual == false && !enabled) ? factor : nil))
            } else {
                state.controls[kind.control] = .init(value: .bool(enabled), active: actual, issue: admitted ? nil : .init("demonicMahjong.issue.matchUnavailable"),
                    binding: binding, dormant: enabled && actual != true)
            }
        }
    }
}
