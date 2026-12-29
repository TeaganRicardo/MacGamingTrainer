import Foundation

enum DemonicMahjongGoldMultiplier {
    private static let releaseOwner = String(repeating: "0", count: 32)

    private static func consistent(_ status: DemonicMahjongNativeStatus) -> Bool {
        guard let points = status.goldMultiplierPoints, (50...500).contains(points),
              let available = status.goldMultiplierAvailable else { return false }
        if available {
            guard let owner = status.goldMultiplierOwner, DemonicMahjongMatch.validOwner(owner), owner != releaseOwner else { return false }
        }
        if let active = status.goldMultiplierActive { return available && active == (points != 100) }
        return true
    }

    struct Request: Codable {
        let owner: String
        let points: Int

        init(_ params: BackendFields) throws {
            guard Set(params.keys) == ["goldMultiplierOwner", "value"],
                  case .string(let owner) = params["goldMultiplierOwner"], DemonicMahjongMatch.validOwner(owner),
                  let value = params["value"]?.number, value.isFinite,
                  let points = Int(exactly: (value * 100).rounded()), Double(points) / 100 == value,
                  (50...500).contains(points), points == 100 || owner != releaseOwner else {
                throw WorkerFailure.invalid("Invalid current coin multiplier.")
            }
            self.owner = owner; self.points = points
        }

        private var valid: Bool {
            DemonicMahjongMatch.validOwner(owner) && (50...500).contains(points) && (points == 100 || owner != releaseOwner)
        }
        private struct NativeReceipt: Decodable {
            let command, owner: String
            let requested: Int
            let actual: Int?
            let status: DemonicMahjongNativeStatus
        }
        private func admits(_ status: DemonicMahjongNativeStatus) -> Bool {
            status.runtimeReady && consistent(status) &&
                (points == 100 || (status.goldMultiplierAvailable == true && status.goldMultiplierOwner == owner))
        }
        private func decode(_ data: Data) -> DemonicMahjongMutation.Receipt? {
            guard let receipt = try? JSONDecoder().decode(NativeReceipt.self, from: data),
                  receipt.command == "gold_multiplier", receipt.owner == owner,
                  receipt.requested == points, receipt.actual == points, receipt.status.consistent,
                  admits(receipt.status), receipt.status.goldMultiplierPoints == points else { return nil }
            if points == 100 {
                guard receipt.status.goldMultiplierActive != true else { return nil }
            } else {
                guard receipt.status.goldMultiplierActive == true else { return nil }
            }
            return .init(status: receipt.status, proof: [
                "command": receipt.command, "owner": owner, "requested": points, "actual": points
            ])
        }
        func mutation() throws -> DemonicMahjongMutation {
            guard valid else { throw WorkerFailure.invalid("Invalid coin multiplier receipt identity.") }
            return .init(method: "gold_multiplier",
                packet: Data("gold_multiplier:\(owner):\(points)".utf8),
                proofContext: try JSONEncoder().encode(self),
                definiteRefusals: [-20: WorkerFailure("stale_action", "demonicMahjong.issue.matchUnavailable")],
                admits: admits, decode: decode)
        }
        static func recoveryExpectation(_ context: Data) throws -> DemonicMahjongMutation? {
            try JSONDecoder().decode(Self.self, from: context).mutation()
        }
    }

    static func project(_ state: inout WorkbenchState, status: DemonicMahjongNativeStatus?, writable: Bool) {
        let unavailable = WorkbenchState.Text("demonicMahjong.issue.matchUnavailable")
        guard state.connected, let status, consistent(status), let points = status.goldMultiplierPoints else {
            state.controls["coinMultiplier"] = .init(issue: unavailable)
            return
        }
        let owner = status.goldMultiplierAvailable == true ? status.goldMultiplierOwner : points != 100 ? releaseOwner : nil
        let binding = writable ? owner.map { ["goldMultiplierOwner": BackendValue.string($0)] } : nil
        let value = BackendValue(number: Double(points) / 100)
        let effective = status.goldMultiplierActive == true || (status.goldMultiplierActive == false && points == 100)
        state.controls["coinMultiplier"] = .init(value: value, issue: binding == nil ? unavailable : nil,
            binding: binding, readback: .init(kind: .configured, value: effective ? value : nil))
    }
}
