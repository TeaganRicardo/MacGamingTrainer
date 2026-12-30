import Foundation

extension DemonicMahjongRoleUnlock.Request {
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
        makeMutation(context: try JSONEncoder().encode(Expected(method: method, owner: owner, catalog: catalogString, requested: requested)))
    }
    static func recoveryExpectation(_ context: Data) -> DemonicMahjongMutation? {
        guard let expected = try? JSONDecoder().decode(Expected.self, from: context) else { return nil }
        var params: BackendFields = ["profileOwner": .string(expected.owner), "roleCatalog": .string(expected.catalog)]
        if expected.method == "unlock_character" { params["id"] = .string(String(expected.requested)) }
        guard let request = try? Self(method: expected.method,params: params), request.requested == expected.requested else { return nil }
        return request.makeMutation(context: context)
    }
    private func makeMutation(context: Data) -> DemonicMahjongMutation {
        DemonicMahjongMutation(
            method: method, packet: Data(packet.utf8), proofContext: context,
            definiteRefusals: [
                -10: WorkerFailure.invalid("Invalid native character unlock"),
                -20: WorkerFailure("stale_action", "demonicMahjong.issue.profileUnavailable"),
            ],
            admits: { status in
                status.runtimeReady && status.profileConsistent && admits(owner: status.profileOwner, status: status.characterCatalog)
            },
            decode: { data in
                guard let receipt = try? JSONDecoder().decode(NativeReceipt.self, from: data),
                      let status = receipt.status, status.consistent, status.runtimeReady, status.profileConsistent,
                      confirms(command: receipt.command, echoedOwner: receipt.owner, requested: receipt.requested,
                               actual: receipt.actual, statusOwner: status.profileOwner, status: status.characterCatalog) else { return nil }
                return .init(status: status, proof: ["owner": receipt.owner,
                    "requested": Int(receipt.requested), "actual": Int(receipt.requested),
                    "catalog": catalog.map(Int.init), "unlocked": status.characterCatalog!.unlocked.map(Int.init)])
            })
    }
}
