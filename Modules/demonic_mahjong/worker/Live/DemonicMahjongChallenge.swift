import Foundation

enum DemonicMahjongChallenge {
    private static let releaseOwner = String(repeating:"0", count:32)

    private static func consistent(_ status: DemonicMahjongNativeStatus) -> Bool {
        guard let available = status.oneHealthAvailable, let enabled = status.oneHealthEnabled,
              available == (status.oneHealthOwner.map(DemonicMahjongMatch.validOwner) ?? false) else { return false }
        if status.oneHealth == true { return available && enabled }
        return status.oneHealth == nil || available
    }

    struct Request: Codable {
        let owner: String
        let enabled: Bool
        init(_ params: BackendFields) throws {
            guard Set(params.keys) == ["challengeOwner","enabled"],
                  case .string(let owner) = params["challengeOwner"],
                  DemonicMahjongMatch.validOwner(owner),
                  case .bool(let enabled) = params["enabled"], !enabled || owner != releaseOwner else {
                throw WorkerFailure.invalid("Invalid one-health challenge request.")
            }
            self.owner = owner; self.enabled = enabled
        }
        private var valid: Bool {
            DemonicMahjongMatch.validOwner(owner) && (!enabled || owner != releaseOwner)
        }
        private func admits(_ status: DemonicMahjongNativeStatus) -> Bool {
            guard status.runtimeReady, consistent(status) else { return false }
            return !enabled || status.oneHealthAvailable == true && status.oneHealthOwner == owner
        }
        private struct NativeReceipt: Decodable {
            let command, owner: String
            let requested: Int
            let actual: Int?
            let status: DemonicMahjongNativeStatus
        }
        private func decode(_ data: Data) -> DemonicMahjongMutation.Receipt? {
            let expected = enabled ? 1 : 0
            guard let proof = try? JSONDecoder().decode(NativeReceipt.self, from: data),
                  proof.command == "one_health", proof.owner == owner,
                  proof.requested == expected, proof.actual == expected, proof.status.consistent,
                  proof.status.runtimeReady, consistent(proof.status), proof.status.oneHealthEnabled == enabled else { return nil }
            if enabled {
                guard admits(proof.status), proof.status.oneHealth == true,
                      DemonicMahjongMatch.Vital.maxHealth.reading(match:proof.status.match,map:proof.status.mapVitals)?.value == 1 else { return nil }
            } else {
                guard proof.status.oneHealth != true else { return nil }
            }
            return .init(status:proof.status,proof:["command":proof.command,"owner":owner,"requested":expected,"actual":expected])
        }
        func mutation() throws -> DemonicMahjongMutation {
            guard valid else { throw WorkerFailure.invalid("Invalid one-health challenge identity.") }
            return .init(method:"set_one_health",packet:Data("one_health:\(owner):\(enabled ? 1 : 0)".utf8),
                proofContext:try JSONEncoder().encode(self),
                definiteRefusals:[-20:WorkerFailure("stale_action","demonicMahjong.issue.matchUnavailable")],
                admits:admits,decode:decode)
        }
    }
    static func recover(method: String,proofContext: Data) throws -> DemonicMahjongMutation? {
        guard method == "set_one_health" else { return nil }
        return try JSONDecoder().decode(Request.self,from:proofContext).mutation()
    }
    static func project(_ state: inout WorkbenchState,status: DemonicMahjongNativeStatus?,writable:Bool) {
        let unavailable = WorkbenchState.Text(state.connected ? "demonicMahjong.issue.matchUnavailable" : "demonicMahjong.issue.notConnected")
        guard state.connected,let status,consistent(status),let enabled=status.oneHealthEnabled else {
            state.controls["oneHealthChallenge"] = .init(issue:unavailable)
            return
        }
        let owner = status.oneHealthAvailable == true ? status.oneHealthOwner : enabled ? releaseOwner : nil
        let admitted=writable && owner != nil
        let actual=status.oneHealth
        state.controls["oneHealthChallenge"] = .init(value:.bool(enabled),active:actual,
            issue:admitted ? nil : unavailable,
            binding:admitted ? ["challengeOwner":.string(owner!)] : nil,
            dormant:enabled && actual != true)
        if enabled {
            state.controls["maxHealth"]?.issue = .init("demonicMahjong.issue.challengeActive")
            state.controls["maxHealth"]?.binding = nil
        }
    }
}
