import Foundation

enum DemonicMahjongAltar {
    private static func available(_ status: DemonicMahjongNativeStatus) -> Bool {
        status.altarForceAvailable == true && status.altarRemaining == 0 &&
            status.altarOwner.map(DemonicMahjongMatch.validOwner) == true
    }

    struct ForceRequest: Codable {
        let owner: String
        init(_ params: BackendFields) throws {
            guard Set(params.keys) == ["altarOwner"], case .string(let owner) = params["altarOwner"],
                  DemonicMahjongMatch.validOwner(owner) else {
                throw WorkerFailure.invalid("Invalid current Spirit Altar generation.")
            }
            self.owner = owner
        }
        private func admits(_ status: DemonicMahjongNativeStatus) -> Bool {
            status.runtimeReady && DemonicMahjongAltar.available(status) && status.altarOwner == owner
        }
        private struct NativeReceipt: Decodable {
            let command, owner: String
            let requested: Int32
            let actual: Int32?
            let status: DemonicMahjongNativeStatus
        }
        private func decode(_ data: Data) -> DemonicMahjongMutation.Receipt? {
            guard let proof = try? JSONDecoder().decode(NativeReceipt.self, from: data),
                  proof.command == "altar_reroll", proof.owner == owner,
                  proof.requested == 1, proof.actual == 1, proof.status.consistent,
                  proof.status.runtimeReady, DemonicMahjongAltar.available(proof.status),
                  proof.status.altarOwner != owner else { return nil }
            return .init(status: proof.status,
                proof: ["command":proof.command, "owner":owner, "requested":1, "actual":1])
        }
        func mutation() throws -> DemonicMahjongMutation {
            guard DemonicMahjongMatch.validOwner(owner) else {
                throw WorkerFailure.invalid("Invalid altar receipt identity.")
            }
            return .init(method: "altar_reroll", packet: Data("altar_reroll:\(owner)".utf8),
                proofContext: try JSONEncoder().encode(self),
                definiteRefusals: [-20: WorkerFailure("stale_action", "demonicMahjong.issue.altarUnavailable")],
                admits: admits, decode: decode)
        }
    }
    static func recover(_ context: Data) throws -> DemonicMahjongMutation {
        try JSONDecoder().decode(ForceRequest.self, from: context).mutation()
    }
    static func project(_ state: inout WorkbenchState, status: DemonicMahjongNativeStatus?, writable: Bool) {
        let unavailable = WorkbenchState.Text(state.connected ? "demonicMahjong.issue.altarUnavailable" : "demonicMahjong.issue.notConnected")
        let binding: BackendFields? = state.connected && writable ? status.flatMap { value in
            guard available(value), let owner = value.altarOwner else { return nil }
            return ["altarOwner": .string(owner)]
        } : nil
        state.controls["forceAltarReroll"] = .init(
            issue: binding == nil ? unavailable : nil, binding: binding)
    }
}
