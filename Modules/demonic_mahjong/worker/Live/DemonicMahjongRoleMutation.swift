import Foundation

extension DemonicMahjongRoles.Request {
    private struct Expected: Codable {
        let method, owner, roster: String
        let id, target: Int32
    }
    private struct NativeReceipt: Decodable {
        let command, owner, role: String
        let requested: Int32
        let actual: Int32?
        let status: DemonicMahjongNativeStatus?
    }
    func mutation() throws -> DemonicMahjongMutation {
        makeMutation(context: try JSONEncoder().encode(Expected(method: method, owner: owner, roster: rosterString, id: id, target: target)))
    }
    static func recoveryExpectation(_ context: Data) -> DemonicMahjongMutation? {
        guard let expected = try? JSONDecoder().decode(Expected.self, from: context) else { return nil }
        var params: BackendFields = ["profileOwner": .string(expected.owner), "roleRoster": .string(expected.roster)]
        if expected.method == "raise_character_level" {
            params["character"] = .string(String(expected.id)); params["level"] = .integer(Int64(expected.target))
        }
        guard let request = try? Self(method: expected.method, params: params),
              request.id == expected.id, request.target == expected.target else { return nil }
        return request.makeMutation(context: context)
    }
    private func makeMutation(context: Data) -> DemonicMahjongMutation {
        DemonicMahjongMutation(
            method: method, packet: Data(packet.utf8), proofContext: context,
            definiteRefusals: [
                -10: WorkerFailure.invalid("Invalid native owned character operation"),
                -20: WorkerFailure("stale_action", "demonicMahjong.issue.profileUnavailable"),
            ],
            admits: { status in
                status.runtimeReady && status.profileConsistent && admits(owner: status.profileOwner, rows: status.roles)
            },
            decode: { data in
                guard let receipt = try? JSONDecoder().decode(NativeReceipt.self, from: data),
                      let status = receipt.status, status.consistent, status.runtimeReady, status.profileConsistent,
                      confirms(command: receipt.command, echoedOwner: receipt.owner, echoedID: receipt.role,
                               requested: receipt.requested, actual: receipt.actual, statusOwner: status.profileOwner,
                               rows: status.roles) else { return nil }
                return .init(status: status, proof: ["owner": receipt.owner, "role": receipt.role,
                    "requested": Int(receipt.requested), "actual": Int(receipt.requested), "roster": roster.map(Int.init)])
            })
    }
}
