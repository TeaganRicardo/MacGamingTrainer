import Foundation

/// A receipt confirms the one-shot arrangement, not the future draw. Actual
/// consumption has its own native outcome and never runs from a Host timer.
enum DemonicMahjongNextDraw {
    struct Status: Decodable {
        let owner: String?
        let version: Int32
        let available: Bool
        let target: Int32
        let state: String
        let faces: [Int32]
        let legalAvailable: Bool?

        var consistent: Bool {
            ["idle","armed","applied","expired","unconfirmed"].contains(state) &&
                (state == "idle" ? target == 0 : (1...35).contains(target)) &&
                faces.count <= 34 && Set(faces).count == faces.count && faces.allSatisfy { (1...34).contains($0) } &&
                (owner.map(DemonicMahjongProgression.validToken) ?? !available) &&
                (available || faces.isEmpty)
        }
    }
    struct Request: Codable {
        let owner: String
        let version, target: Int32

        init(command: String, fields: BackendFields) throws {
            guard command == "next_player_draw", Set(fields.keys) == ["nextDrawOwner", "nextDrawVersion", "face"],
                  case .string(let owner) = fields["nextDrawOwner"], DemonicMahjongProgression.validToken(owner),
                  let raw = fields["nextDrawVersion"]?.number, let version = Int32(exactly: raw),
                  case .string(let face) = fields["face"], let target = Int32(face),
                  String(target) == face, (0...35).contains(target) else {
                throw WorkerFailure.invalid("Invalid next draw arrangement.")
            }
            self.owner = owner; self.version = version; self.target = target
        }
        private var valid: Bool { DemonicMahjongProgression.validToken(owner) && (0...35).contains(target) }
        private func admits(_ native: DemonicMahjongNativeStatus) -> Bool {
            guard native.runtimeReady, let draw = native.nextDraw, draw.consistent else { return false }
            if target == 0 { return true }
            guard draw.available, draw.owner == owner, draw.version == version else { return false }
            return target == 35 ? draw.legalAvailable == true : draw.faces.contains(target)
        }
        private struct Receipt: Decodable {
            let command, owner: String
            let requested: Int32
            let actual: Int32?
            let status: DemonicMahjongNativeStatus?
        }
        private func decode(_ data: Data) -> DemonicMahjongMutation.Receipt? {
            guard let receipt = try? JSONDecoder().decode(Receipt.self, from: data),
                  receipt.command == "next_player_draw", receipt.owner == owner,
                  receipt.requested == target, receipt.actual == target, let status = receipt.status,
                  status.consistent, let draw = status.nextDraw, draw.consistent,
                  draw.target == target, draw.state == (target == 0 ? "idle" : "armed"),
                  (target == 0 || (draw.owner == owner && draw.version == version)) else {
                return nil
            }
            return .init(status: status, proof: ["owner": owner, "requested": Int(target), "actual": Int(target)])
        }
        func mutation() throws -> DemonicMahjongMutation {
            guard valid else { throw WorkerFailure.invalid("Invalid retained next draw arrangement.") }
            return .init(method: "next_player_draw", packet: Data("next_player_draw:\(owner):\(version):\(target)".utf8),
                proofContext: try JSONEncoder().encode(self),
                definiteRefusals: [-20: WorkerFailure("stale_action", "demonicMahjong.issue.matchUnavailable")],
                admits: admits, decode: decode)
        }
        static func recoveryExpectation(method: String, context: Data) -> DemonicMahjongMutation? {
            guard method == "next_player_draw", let expected = try? JSONDecoder().decode(Self.self, from: context) else { return nil }
            return try? expected.mutation()
        }
    }
    static func project(_ state: inout WorkbenchState, status: Status?, writable: Bool) {
        let unavailable = WorkbenchState.Text("demonicMahjong.issue.matchUnavailable")
        let draw = state.connected && status?.consistent == true ? status : nil
        var choices: [WorkbenchState.Choice] = []
        if draw?.available == true || draw?.state == "armed" {
            choices.append(.init(id: "0", names: ["en": "Clear arrangement", "zh-CN": "清除安排"]))
        }
        if draw?.available == true {
            choices += (draw?.faces ?? []).map { .init(id: String($0), names: DemonicMahjongTiles.name($0)) }
            if draw?.legalAvailable == true {
                choices.append(.init(id: "35", names: ["en": "Prefer an existing winning tile", "zh-CN": "优先已有合法听牌"]))
            }
        }
        let target = draw?.state == "armed" ? draw?.target ?? 0 : 0
        let selected = choices.contains { $0.id == String(target) } ? String(target) : "0"
        let admitted = writable && !choices.isEmpty
        let binding: BackendFields? = admitted ? [
            "nextDrawOwner": .string(draw?.owner ?? String(repeating: "0", count: 32)),
            "nextDrawVersion": .integer(Int64(draw?.version ?? 0))
        ] : nil
        state.controls["nextDrawChoice"] = .init(issue: choices.isEmpty ? unavailable : nil,
            choices: choices, selected: choices.isEmpty ? nil : .string(selected))
        state.controls["nextPlayerDraw"] = .init(issue: admitted ? nil : unavailable, binding: binding)
    }
}
