import Foundation

extension DemonicMahjongSpiritProgress.Request {
    private struct Expected: Codable {
        let kind: DemonicMahjongSpiritProgress.Kind
        let owner, selectionToken: String
        let target: UInt32
    }
    private struct NativeReceipt: Decodable {
        let command, owner, selection: String
        let requested: UInt32
        let actual: UInt32?
        let status: DemonicMahjongNativeStatus?
    }
    func mutation() throws -> DemonicMahjongMutation {
        makeMutation(context: try JSONEncoder().encode(Expected(kind: kind, owner: physical.owner,
            selectionToken: physical.selectionToken, target: target)))
    }
    static func recoveryExpectation(method: String, context: Data) -> DemonicMahjongMutation? {
        guard let expected = try? JSONDecoder().decode(Expected.self, from: context), expected.kind.rawValue == method else { return nil }
        let value: BackendValue = expected.kind == .growth ? .real(Double(Float(bitPattern: expected.target))) : .integer(Int64(expected.target))
        guard let request = try? Self(kind: expected.kind, params: ["instance": .string(expected.selectionToken),
            "spiritOwner": .string(expected.owner), "value": value]), request.target == expected.target else { return nil }
        return request.makeMutation(context: context)
    }
    private func makeMutation(context: Data) -> DemonicMahjongMutation {
        DemonicMahjongMutation(method: kind.rawValue, packet: Data(packet.utf8), proofContext: context,
            definiteRefusals: [-20: WorkerFailure("stale_action", "demonicMahjong.issue.matchUnavailable")],
            admits: { $0.runtimeReady && admits(inventory: $0.inventory, status: $0.spiritProgress) },
            decode: { data in
                guard let r = try? JSONDecoder().decode(NativeReceipt.self, from: data), let status = r.status,
                      status.consistent, status.runtimeReady,
                      confirms(command: r.command, owner: r.owner, selection: r.selection, requested: r.requested,
                               actual: r.actual, inventory: status.inventory, status: status.spiritProgress) else { return nil }
                return .init(status: status, proof: ["owner": r.owner, "selection": r.selection,
                    "requested": Int64(r.requested), "actual": Int64(r.actual!)])
            })
    }
}
