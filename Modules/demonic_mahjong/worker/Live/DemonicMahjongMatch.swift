import Foundation

enum DemonicMahjongMatch {
    struct Status: Decodable {
        let ownerObservation: DemonicMahjongNativeStatus.OwnerObservation
        let sceneInstance: Int32?
        let roundEnded: Bool?
        let playerInstance: Int32?
        let statisticsInstance: Int32?
        let scoreboardInstance: Int32?
        let health: Int32?
        let maxHealth: Int32?
        let soul: Int32?
        let maxSoul: Int32?
        let turnCount: Int32?
        let openingSwapsLeft: Int32?
        let drawsLeft: Int32?
        let drawsTotal: Int32?
        let fetchNumber: Int32?
        let huSlotCursor: Int32?
        let drawOwner: String?
        // The installed game uses System.Decimal (96-bit), not Double.
        let playerScore: String?
        let opponentScore: String?
        let statisticsPlayerScore: String?
        let statisticsOpponentScore: String?

        var consistent: Bool {
            (ownerObservation == .present) == (sceneInstance != nil) &&
                (ownerObservation == .present) == (roundEnded != nil) &&
                (drawOwner.map { validOwner($0) && ownerObservation == .present &&
                    roundEnded == false && playerInstance != nil && statisticsInstance != nil &&
                    drawsLeft != nil && drawsTotal != nil } ?? true)
        }
    }

    struct DrawRequest: Codable {
        let owner: String
        let value: Int32

        init(_ params: BackendFields) throws {
            guard Set(params.keys) == ["drawOwner", "value"],
                  case .string(let owner) = params["drawOwner"], validOwner(owner),
                  let raw = params["value"]?.number, let value = Int32(exactly: raw), value >= 0 else {
                throw WorkerFailure.invalid("Invalid remaining-draw edit.")
            }
            self.owner = owner
            self.value = value
        }

        var valid: Bool { validOwner(owner) && value >= 0 }
        private var packet: Data { Data("match_draws_left:\(owner):\(value)".utf8) }

        func admits(_ status: DemonicMahjongNativeStatus) -> Bool {
            guard status.runtimeReady, let match = status.match, match.consistent,
                  match.drawOwner == owner, match.roundEnded == false,
                  let current = match.drawsLeft, current >= 0 else { return false }
            return true
        }

        private struct NativeReceipt: Decodable {
            let command, owner: String
            let requested: Int32
            let actual: Int32?
            let status: DemonicMahjongNativeStatus
        }

        func decode(_ data: Data) -> DemonicMahjongMutation.Receipt? {
            guard let receipt = try? JSONDecoder().decode(NativeReceipt.self, from: data),
                  receipt.command == "match_draws_left", receipt.owner == owner,
                  receipt.requested == value, receipt.actual == value,
                  receipt.status.consistent, admits(receipt.status),
                  receipt.status.match?.drawsLeft == value else { return nil }
            return .init(status: receipt.status, proof: [
                "command": receipt.command, "owner": owner, "requested": value, "actual": value
            ])
        }

        func mutation() throws -> DemonicMahjongMutation {
            guard valid else { throw WorkerFailure.invalid("Invalid remaining-draw receipt identity.") }
            return .init(method: "set_draws_remaining", packet: packet,
                proofContext: try JSONEncoder().encode(self),
                definiteRefusals: [-20: WorkerFailure("stale_action", "demonicMahjong.issue.matchUnavailable")],
                admits: admits, decode: decode)
        }
    }

    static func validOwner(_ token: String) -> Bool {
        token.utf8.count == 32 && token.utf8.allSatisfy {
            (48...57).contains($0) || (97...102).contains($0)
        }
    }

    static func recover(method: String, proofContext: Data) throws -> DemonicMahjongMutation? {
        guard method == "set_draws_remaining" else { return nil }
        return try JSONDecoder().decode(DrawRequest.self, from: proofContext).mutation()
    }

    static func project(_ state: inout WorkbenchState, status: Status?, writable: Bool) {
        let current = state.connected ? status?.drawsLeft.flatMap { $0 >= 0 ? BackendValue.integer(Int64($0)) : nil } : nil
        let binding: BackendFields? = status?.drawOwner.flatMap { validOwner($0) ? ["drawOwner": .string($0)] : nil }
        let admitted = writable && status?.roundEnded == false && current != nil && binding != nil
        state.controls["drawsRemaining"] = .init(value: current,
            issue: admitted ? nil : .init("demonicMahjong.issue.matchUnavailable"),
            binding: admitted ? binding : nil)
    }
}
