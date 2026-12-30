import Foundation

extension DemonicMahjongDifficulty.Request {
    private struct Expected: Codable {
        let owner: String
        let count, requested: Int32
    }
    private struct NativeReceipt: Decodable {
        let command, owner: String
        let requested: Int32
        let actual: Int32?
        let status: DemonicMahjongNativeStatus?
    }
    func mutation() throws -> DemonicMahjongMutation {
        makeMutation(context: try JSONEncoder().encode(Expected(owner: owner, count: count, requested: requested)))
    }
    static func recoveryExpectation(_ context: Data) -> DemonicMahjongMutation? {
        guard let expected = try? JSONDecoder().decode(Expected.self, from: context),
              let request = try? Self(params: ["profileOwner": .string(expected.owner),
                "difficultyCount": .integer(Int64(expected.count)), "id": .string(String(expected.requested))]) else { return nil }
        return request.makeMutation(context: context)
    }
    private func makeMutation(context: Data) -> DemonicMahjongMutation {
        DemonicMahjongMutation(method: method, packet: Data(packet.utf8), proofContext: context,
            definiteRefusals: [-20: WorkerFailure("stale_action", "demonicMahjong.issue.profileUnavailable")],
            admits: { status in
                status.runtimeReady && status.profileConsistent && admits(owner: status.profileOwner, status: status.difficulty)
            },
            decode: { data in
                guard let receipt = try? JSONDecoder().decode(NativeReceipt.self, from: data),
                      let actual = receipt.actual, let status = receipt.status,
                      status.consistent, status.runtimeReady, status.profileConsistent,
                      confirms(command: receipt.command, echoedOwner: receipt.owner, requested: receipt.requested,
                               actual: actual, statusOwner: status.profileOwner, status: status.difficulty) else { return nil }
                return .init(status: status, proof: ["owner": receipt.owner, "count": Int(count),
                    "requested": Int(receipt.requested), "actual": Int(actual)])
            })
    }
}
