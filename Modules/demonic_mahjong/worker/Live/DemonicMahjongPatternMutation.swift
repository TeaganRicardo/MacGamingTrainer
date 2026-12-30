import Foundation

extension DemonicMahjongPatterns.Request {
    private struct Expected: Codable {
        let method, owner, catalog: String
        let requested: Int32
    }
    private struct NativeReceipt: Decodable {
        let command, owner: String
        let requested: Int32
        let actual: Int32?
        let status: DemonicMahjongNativeStatus?
    }
    func mutation() throws -> DemonicMahjongMutation {
        let context = try JSONEncoder().encode(Expected(method: method, owner: owner,
            catalog: catalog.map(String.init).joined(separator: ","), requested: requested))
        return makeMutation(context: context)
    }
    static func recoveryExpectation(_ context: Data) -> DemonicMahjongMutation? {
        guard let expected = try? JSONDecoder().decode(Expected.self, from: context) else { return nil }
        var params: BackendFields = ["profileOwner": .string(expected.owner), "patternCatalog": .string(expected.catalog)]
        if expected.method == "unlock_pattern" { params["id"] = .string(String(expected.requested)) }
        guard let request = try? Self(method: expected.method, params: params),
              request.requested == expected.requested else { return nil }
        return request.makeMutation(context: context)
    }
    private func makeMutation(context: Data) -> DemonicMahjongMutation {
        DemonicMahjongMutation(
            method: method, packet: Data(packet.utf8), proofContext: context,
            definiteRefusals: [
                -10: WorkerFailure.invalid("Invalid native profile pattern operation"),
                -20: WorkerFailure("stale_action", "demonicMahjong.issue.profileUnavailable"),
            ],
            admits: { status in
                status.runtimeReady && status.profileConsistent && admits(owner: status.profileOwner, status: status.patterns)
            },
            decode: { data in
                guard let receipt = try? JSONDecoder().decode(NativeReceipt.self, from: data),
                      let status = receipt.status, status.consistent, status.runtimeReady, status.profileConsistent,
                      confirms(command: receipt.command, echoedOwner: receipt.owner,
                               requested: receipt.requested, actual: receipt.actual,
                               statusOwner: status.profileOwner, status: status.patterns) else { return nil }
                return .init(status: status, proof: ["owner": receipt.owner,
                    "requested": Int(receipt.requested), "actual": Int(receipt.requested),
                    "catalog": catalog.map(Int.init), "unlocked": status.patterns!.unlocked.map(Int.init)])
            })
    }
}
