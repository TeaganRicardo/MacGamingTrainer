import Foundation

enum DemonicMahjongCorpsePoison {
    struct Status: Decodable {
        let owner: String
        let count: Int32
        var consistent: Bool { DemonicMahjongMatch.validOwner(owner) && count >= 0 }
    }
    struct Request: Codable {
        let owner: String
        init(_ params: BackendFields) throws {
            guard Set(params.keys) == ["corpsePoisonOwner"], case .string(let owner) = params["corpsePoisonOwner"],
                  DemonicMahjongMatch.validOwner(owner) else {
                throw WorkerFailure.invalid("Invalid current corpse poison owner.")
            }
            self.owner = owner
        }
        private func admits(_ status: DemonicMahjongNativeStatus) -> Bool {
            status.runtimeReady && status.corpsePoison?.consistent == true && status.corpsePoison?.owner == owner
        }
        private struct NativeReceipt: Decodable {
            let command, owner: String
            let requested: Int32
            let actual: Int32?
            let status: DemonicMahjongNativeStatus
        }
        private func decode(_ data: Data) -> DemonicMahjongMutation.Receipt? {
            guard let proof = try? JSONDecoder().decode(NativeReceipt.self, from: data),
                  proof.command == "clear_corpse_poison", proof.owner == owner, proof.requested == 0, proof.actual == 0,
                  proof.status.consistent, admits(proof.status), proof.status.corpsePoison?.count == 0 else { return nil }
            return .init(status: proof.status, proof: ["command":proof.command,"owner":owner,"requested":0,"actual":0])
        }
        func mutation() throws -> DemonicMahjongMutation {
            guard DemonicMahjongMatch.validOwner(owner) else { throw WorkerFailure.invalid("Invalid corpse poison receipt identity.") }
            return .init(method: "clear_corpse_poison", packet: Data("clear_corpse_poison:\(owner)".utf8),
                proofContext: try JSONEncoder().encode(self),
                definiteRefusals: [-20:WorkerFailure("stale_action","demonicMahjong.issue.corpsePoisonUnavailable")], admits: admits, decode: decode)
        }
    }
    static func recover(_ context: Data) throws -> DemonicMahjongMutation {
        try JSONDecoder().decode(Request.self, from: context).mutation()
    }
    static func project(_ state: inout WorkbenchState, status: DemonicMahjongNativeStatus?, writable: Bool) {
        let unavailable = WorkbenchState.Text(state.connected ? "demonicMahjong.issue.corpsePoisonUnavailable" : "demonicMahjong.issue.notConnected")
        let current = state.connected ? status?.corpsePoison.flatMap { $0.consistent ? $0 : nil } : nil
        let binding: BackendFields? = writable ? current.flatMap { value in
            value.count > 0 ? ["corpsePoisonOwner":.string(value.owner)] : nil
        } : nil
        state.controls["clearCorpsePoison"] = .init(issue: binding == nil ? unavailable : nil,
            binding: binding)
    }
}
