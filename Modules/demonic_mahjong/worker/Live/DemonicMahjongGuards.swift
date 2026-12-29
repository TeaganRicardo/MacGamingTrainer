import Foundation

enum DemonicMahjongGuards {
    private static let releaseOwner = String(repeating: "0", count: 32)

    enum Kind: String, Codable, CaseIterable {
        case health, soul

        var control: String { self == .health ? "infiniteHealth" : "infiniteSoul" }
        func owner(_ status: DemonicMahjongNativeStatus) -> String? {
            self == .health ? status.healthGuardOwner : status.soulGuardOwner
        }
        func available(_ status: DemonicMahjongNativeStatus) -> Bool? {
            self == .health ? status.healthGuardAvailable : status.soulGuardAvailable
        }
        func enabled(_ status: DemonicMahjongNativeStatus) -> Bool? {
            self == .health ? status.healthGuardEnabled : status.soulGuardEnabled
        }
        func active(_ status: DemonicMahjongNativeStatus) -> Bool? {
            self == .health ? status.healthGuard : status.soulGuard
        }
        func consistent(_ status: DemonicMahjongNativeStatus) -> Bool {
            guard let enabled = enabled(status), let available = available(status) else { return false }
            guard available == (owner(status).map(DemonicMahjongMatch.validOwner) ?? false) else { return false }
            if let active = active(status) { return available && active == enabled }
            return true
        }
    }

    struct Request: Codable {
        let vital: Kind
        let owner: String
        let enabled: Bool

        init(_ params: BackendFields) throws {
            guard Set(params.keys) == ["vital", "guardOwner", "enabled"],
                  case .string(let id) = params["vital"], let vital = Kind(rawValue: id),
                  case .string(let owner) = params["guardOwner"], DemonicMahjongMatch.validOwner(owner),
                  case .bool(let enabled) = params["enabled"], !enabled || owner != releaseOwner else {
                throw WorkerFailure.invalid("Invalid resource guard request.")
            }
            self.vital = vital
            self.owner = owner
            self.enabled = enabled
        }

        private var valid: Bool {
            DemonicMahjongMatch.validOwner(owner) && (!enabled || owner != releaseOwner)
        }
        private func admits(_ status: DemonicMahjongNativeStatus) -> Bool {
            guard status.runtimeReady, vital.consistent(status) else { return false }
            if !enabled { return true } // releases only this process's guard intent
            return vital.available(status) == true && vital.owner(status) == owner
        }

        private struct NativeReceipt: Decodable {
            let command, owner: String
            let vital: Kind
            let requested: Int32
            let actual: Int32?
            let status: DemonicMahjongNativeStatus
        }

        private func decode(_ data: Data) -> DemonicMahjongMutation.Receipt? {
            let expected: Int32 = enabled ? 1 : 0
            guard let receipt = try? JSONDecoder().decode(NativeReceipt.self, from: data),
                  receipt.command == "match_guard", receipt.owner == owner, receipt.vital == vital,
                  receipt.requested == expected, receipt.actual == expected, receipt.status.consistent,
                  receipt.status.runtimeReady, vital.consistent(receipt.status), vital.enabled(receipt.status) == enabled else { return nil }
            if enabled {
                guard vital.active(receipt.status) == true, vital.owner(receipt.status) == owner else { return nil }
            } else {
                guard vital.active(receipt.status) != true else { return nil }
            }
            return .init(status: receipt.status, proof: [
                "command":receipt.command, "owner":owner, "vital":vital.rawValue,
                "requested":expected, "actual":expected
            ])
        }

        func mutation() throws -> DemonicMahjongMutation {
            guard valid else { throw WorkerFailure.invalid("Invalid resource guard receipt identity.") }
            return .init(method: "set_match_guard",
                packet: Data("match_guard:\(owner):\(vital.rawValue):\(enabled ? 1 : 0)".utf8),
                proofContext: try JSONEncoder().encode(self),
                definiteRefusals: [-20: WorkerFailure("stale_action", "demonicMahjong.issue.matchUnavailable")],
                admits: admits, decode: decode)
        }
    }

    static func recover(method: String, proofContext: Data) throws -> DemonicMahjongMutation? {
        guard method == "set_match_guard" else { return nil }
        return try JSONDecoder().decode(Request.self, from: proofContext).mutation()
    }

    static func project(_ state: inout WorkbenchState, status: DemonicMahjongNativeStatus?, writable: Bool) {
        for vital in Kind.allCases {
            guard state.connected, let status, vital.consistent(status), let enabled = vital.enabled(status) else {
                state.controls[vital.control] = .init(issue: .init("demonicMahjong.issue.matchUnavailable"))
                continue
            }
            let actual = vital.active(status)
            let displayedOwner = vital.owner(status).flatMap { DemonicMahjongMatch.validOwner($0) ? $0 : nil }
            // OFF is process-local release even if the active match is gone.
            // The neutral token is never admitted for ON.
            let token = enabled ? (displayedOwner ?? releaseOwner) : (vital.available(status) == true ? displayedOwner : nil)
            let admitted = writable && token != nil
            state.controls[vital.control] = .init(
                value: .bool(enabled), active: actual,
                issue: admitted ? nil : .init("demonicMahjong.issue.matchUnavailable"),
                binding: admitted ? ["guardOwner": .string(token!)] : nil,
                dormant: enabled && actual != true
            )
        }
    }
}
