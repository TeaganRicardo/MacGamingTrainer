import Foundation

/// Separately owned native consumption guards use the same exact toggle
/// receipt shape. Their owner domains and native release are never pooled.
enum DemonicMahjongScopedToggle {
    private static let releaseOwner = String(repeating: "0", count: 32)

    enum Kind: String, Codable, CaseIterable {
        case keepOfferings = "keep_offerings"
        case freeMeta = "free_meta"
        case infiniteGold = "gold_guard"
        case altarGuard = "altar_guard"

        var control: String {
            switch self {
            case .keepOfferings: "keepOfferings"
            case .freeMeta: "freeMetaPurchases"
            case .infiniteGold: "infiniteGold"
            case .altarGuard: "infiniteAltarRerolls"
            }
        }
        var bindingKey: String {
            switch self {
            case .keepOfferings: "offeringOwner"
            case .freeMeta: "profileOwner"
            case .infiniteGold: "goldOwner"
            case .altarGuard: "altarOwner"
            }
        }
        var unavailable: String {
            switch self {
            case .freeMeta: "demonicMahjong.issue.profileUnavailable"
            case .altarGuard: "demonicMahjong.issue.altarUnavailable"
            default: "demonicMahjong.issue.matchUnavailable"
            }
        }

        func owner(_ status: DemonicMahjongNativeStatus) -> String? {
            switch self {
            case .keepOfferings: status.keepOfferingOwner
            case .freeMeta: status.freeMetaOwner
            case .infiniteGold: status.goldGuardOwner
            case .altarGuard: status.altarOwner
            }
        }
        func available(_ status: DemonicMahjongNativeStatus) -> Bool? {
            switch self {
            case .keepOfferings: status.keepOfferingAvailable
            case .freeMeta: status.freeMetaAvailable
            case .infiniteGold: status.goldGuardAvailable
            case .altarGuard: status.altarGuardAvailable
            }
        }
        func enabled(_ status: DemonicMahjongNativeStatus) -> Bool? {
            switch self {
            case .keepOfferings: status.keepOfferingEnabled
            case .freeMeta: status.freeMetaEnabled
            case .infiniteGold: status.goldGuardEnabled
            case .altarGuard: status.altarGuardEnabled
            }
        }
        func active(_ status: DemonicMahjongNativeStatus) -> Bool? {
            switch self {
            case .keepOfferings: status.keepOffering
            case .freeMeta: status.freeMeta
            case .infiniteGold: status.goldGuard
            case .altarGuard: status.altarGuard
            }
        }
        func consistent(_ status: DemonicMahjongNativeStatus) -> Bool {
            guard let enabled = enabled(status), let available = available(status) else { return false }
            if available {
                guard let owner = owner(status), DemonicMahjongMatch.validOwner(owner), owner != releaseOwner else { return false }
                if self == .freeMeta, !status.profileConsistent || status.profileOwner != owner { return false }
            }
            if let active = active(status) { return available && active == enabled }
            return true
        }
    }

    struct Request: Codable {
        let kind: Kind
        let owner: String
        let enabled: Bool

        init(kind: Kind, params: BackendFields) throws {
            guard Set(params.keys) == [kind.bindingKey, "enabled"],
                  case .string(let owner) = params[kind.bindingKey],
                  DemonicMahjongMatch.validOwner(owner),
                  case .bool(let enabled) = params["enabled"], !enabled || owner != releaseOwner else {
                throw WorkerFailure.invalid("Invalid current consumption guard owner.")
            }
            self.kind = kind; self.owner = owner; self.enabled = enabled
        }

        private var valid: Bool {
            DemonicMahjongMatch.validOwner(owner) && (!enabled || owner != releaseOwner)
        }

        private struct NativeReceipt: Decodable {
            let command, owner: String
            let requested: Int32
            let actual: Int32?
            let status: DemonicMahjongNativeStatus
        }

        private func admits(_ status: DemonicMahjongNativeStatus) -> Bool {
            guard status.runtimeReady, kind.consistent(status) else { return false }
            return !enabled || (kind.available(status) == true && kind.owner(status) == owner)
        }

        private func decode(_ data: Data) -> DemonicMahjongMutation.Receipt? {
            let expected: Int32 = enabled ? 1 : 0
            guard let receipt = try? JSONDecoder().decode(NativeReceipt.self, from: data),
                  receipt.command == kind.rawValue, receipt.owner == owner,
                  receipt.requested == expected, receipt.actual == expected,
                  receipt.status.consistent, admits(receipt.status),
                  kind.enabled(receipt.status) == enabled else { return nil }
            if enabled {
                guard kind.active(receipt.status) == true else { return nil }
            } else {
                guard kind.active(receipt.status) != true else { return nil }
            }
            return .init(status: receipt.status, proof: [
                "command": receipt.command, "owner": owner, "requested": expected, "actual": expected
            ])
        }

        func mutation() throws -> DemonicMahjongMutation {
            guard valid else { throw WorkerFailure.invalid("Invalid consumption guard receipt identity.") }
            return .init(method: kind.rawValue,
                packet: Data("\(kind.rawValue):\(owner):\(enabled ? 1 : 0)".utf8),
                proofContext: try JSONEncoder().encode(self),
                definiteRefusals: [-20: WorkerFailure("stale_action", kind.unavailable)],
                admits: admits, decode: decode)
        }

        static func recoveryExpectation(method: String, context: Data) throws -> DemonicMahjongMutation? {
            let request = try JSONDecoder().decode(Self.self, from: context)
            guard request.kind.rawValue == method else { return nil }
            return try request.mutation()
        }
    }

    static func project(_ state: inout WorkbenchState, status: DemonicMahjongNativeStatus?, writable: Bool) {
        for kind in Kind.allCases {
            let unavailable = WorkbenchState.Text(kind.unavailable)
            guard state.connected, let status, kind.consistent(status), let enabled = kind.enabled(status) else {
                state.controls[kind.control] = .init(issue: unavailable)
                continue
            }
            let owner = kind.available(status) == true ? kind.owner(status) : enabled ? releaseOwner : nil
            let binding = writable ? owner.map { [kind.bindingKey: BackendValue.string($0)] } : nil
            state.controls[kind.control] = .init(value: .bool(enabled), active: kind.active(status),
                issue: binding == nil ? unavailable : nil, binding: binding, dormant: enabled && kind.active(status) != true)
        }
    }
}
