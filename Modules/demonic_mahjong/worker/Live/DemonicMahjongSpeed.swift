import Foundation

/// The native coefficient multiplies the game's own current logical time
/// scale. It never represents that stock scale or a disconnected preference.
enum DemonicMahjongSpeed {
    struct Request: Codable {
        let points: Int

        init(_ params: BackendFields) throws {
            guard Set(params.keys) == ["value"], let value = params["value"]?.number, value.isFinite,
                  let points = Int(exactly: (value * 100).rounded()),
                  (25...300).contains(points), Double(points) / 100 == value else {
                throw WorkerFailure.invalid("Invalid game speed coefficient.")
            }
            self.points = points
        }

        init(points: Int) { self.points = points }
        static let neutral = Self(points: 100)

        private struct NativeReceipt: Decodable {
            let command, owner: String
            let requested: Int
            let actual: Int?
            let status: DemonicMahjongNativeStatus?
        }

        private func makeMutation(context: Data) -> DemonicMahjongMutation {
            let coefficient = Double(points) / 100
            return .init(method: "set_game_speed", packet: Data("speed:\(points)".utf8),
                proofContext: context,
                definiteRefusals: [-20: WorkerFailure("not_ready", "demonicMahjong.issue.speedUnavailable")],
                admits: { status in
                    status.runtimeReady && status.speedAvailable == true &&
                    (points == 100 || status.speed != nil)
                },
                decode: { data in
                    guard let receipt = try? JSONDecoder().decode(NativeReceipt.self, from: data),
                          receipt.command == "speed", receipt.owner == "process",
                          receipt.requested == points, receipt.actual == points,
                          let status = receipt.status, status.consistent, status.runtimeReady,
                          status.speed == coefficient else { return nil }
                    return .init(status: status, proof: ["command": "speed", "owner": "process",
                        "requested": points, "actual": points, "coefficient": coefficient])
                }, persistentSpeedTarget: points)
        }

        func mutation() throws -> DemonicMahjongMutation {
            guard (25...300).contains(points) else { throw WorkerFailure.invalid("Invalid speed receipt identity.") }
            return makeMutation(context: try JSONEncoder().encode(self))
        }

        static func recoveryExpectation(_ context: Data) -> DemonicMahjongMutation? {
            guard let request = try? JSONDecoder().decode(Self.self, from: context),
                  (25...300).contains(request.points) else { return nil }
            return request.makeMutation(context: context)
        }
    }

    // Recovery proves a historical action, not today's engine coefficient.
    // Never supersede a newer explicit user preference with an older proof.
    static func recoveredPreference(_ mutation: DemonicMahjongMutation, settled: Bool,
                                    superseded: Bool) -> Int? {
        settled && !superseded ? mutation.persistentSpeedTarget : nil
    }

    static func project(_ state: inout WorkbenchState, status: DemonicMahjongNativeStatus?, writable: Bool,
                        desiredPoints: Int) {
        if !state.connected {
            state.controls["gameSpeed"] = .init(value: BackendValue(number: Double(desiredPoints) / 100),
                readback: .init(kind: .configured))
            return
        }
        let actual = state.connected ? status?.speed.flatMap { value in
            value.isFinite && (0.25...3).contains(value) ? BackendValue(number: value) : nil
        } : nil
        let admitted = writable && status?.speedAvailable == true && actual != nil
        state.controls["gameSpeed"] = .init(value: actual,
            issue: admitted ? nil : .init("demonicMahjong.issue.speedUnavailable"),
            readback: actual.map { .init(kind: .coefficient, value: $0) })
    }
}
