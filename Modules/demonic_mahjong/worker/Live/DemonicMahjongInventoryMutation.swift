import Foundation

extension DemonicMahjongInventory.RemoveSpiritRequest {
    private struct Expected: Codable {
        let selection: String
    }
    private struct NativeReceipt: Decodable {
        let command, owner, selection: String
        let requested: Int32
        let actual: Int32?
        let status: DemonicMahjongNativeStatus?
    }
    func mutation() throws -> DemonicMahjongMutation {
        makeMutation(context: try JSONEncoder().encode(Expected(selection: selectionToken)))
    }
    static func recoveryExpectation(_ context: Data) -> DemonicMahjongMutation? {
        guard let expected = try? JSONDecoder().decode(Expected.self, from: context),
              let owner = expected.selection.split(separator: ":", maxSplits: 1).first,
              let request = try? Self(["instance": .string(expected.selection), "spiritOwner": .string(String(owner))]) else { return nil }
        return request.makeMutation(context: context)
    }
    private func makeMutation(context: Data) -> DemonicMahjongMutation {
        DemonicMahjongMutation(
            method: "remove_spirit", packet: Data(packet.utf8), proofContext: context,
            definiteRefusals: [
                -10: WorkerFailure.invalid("Invalid native owned figurine selection"),
                -20: WorkerFailure("stale_action", "demonicMahjong.issue.matchUnavailable"),
            ],
            admits: { $0.runtimeReady && admits($0.inventory) },
            decode: { data in
                guard let receipt = try? JSONDecoder().decode(NativeReceipt.self, from: data),
                      let status = receipt.status, status.consistent, status.runtimeReady,
                      confirms(command: receipt.command, echoedOwner: receipt.owner, echoedSelection: receipt.selection,
                               requested: receipt.requested, actual: receipt.actual, status: status.inventory) else { return nil }
                return .init(status: status, proof: [
                    "owner": receipt.owner, "selection": receipt.selection,
                    "requested": Int(receipt.requested), "actual": Int(receipt.requested),
                ])
            })
    }
}
