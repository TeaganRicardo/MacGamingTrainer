import Foundation

enum DemonicMahjongEconomy {
    enum Field: String, CaseIterable {
        case coins, spiritSlots, spiritStorageSlots, offeringSlots, drawsPerTurn
    }
    struct Reading: Decodable {
        let owner: String?
        let value, minimum, maximum: Int32
        var consistent: Bool {
            value >= 0 && minimum >= 0 && maximum >= minimum &&
                (owner.map(DemonicMahjongProgression.validToken) ?? true)
        }
    }
    struct Status: Decodable {
        let coins, spiritSlots, spiritStorageSlots, offeringSlots, drawsPerTurn: Reading?
        func reading(_ field: Field) -> Reading? {
            let value: Reading?
            switch field {
            case .coins: value = coins
            case .spiritSlots: value = spiritSlots
            case .spiritStorageSlots: value = spiritStorageSlots
            case .offeringSlots: value = offeringSlots
            case .drawsPerTurn: value = drawsPerTurn
            }
            return value?.consistent == true ? value : nil
        }
    }
    static func project(_ state: inout WorkbenchState, status: Status?, writable: Bool) {
        let unavailable = WorkbenchState.Text(state.connected ? "demonicMahjong.issue.mapOnly" : "demonicMahjong.issue.notConnected")
        // A match may still provide independently observed read-only slot
        // capacity. Override only positively observed, actual map values.
        for field in Field.allCases {
            guard state.connected, let row = status?.reading(field) else {
                if state.controls[field.rawValue] == nil { state.controls[field.rawValue] = .init(issue: unavailable) }
                continue
            }
            let binding = writable ? row.owner.map { ["economyOwner": BackendValue.string($0)] } : nil
            state.controls[field.rawValue] = .init(value: .integer(Int64(row.value)),
                issue: binding == nil ? unavailable : nil,
                binding: binding, minimum: .integer(Int64(row.minimum)), ceiling: .integer(Int64(row.maximum)))
        }
    }

    struct Request {
        let field: Field
        let owner: String
        let value: Int32

        init(_ params: BackendFields) throws {
            guard Set(params.keys) == ["field", "economyOwner", "value"],
                  case .string(let kind) = params["field"], let field = Field(rawValue: kind),
                  case .string(let owner) = params["economyOwner"], DemonicMahjongProgression.validToken(owner),
                  let raw = params["value"]?.number, let value = Int32(exactly: raw), value >= 0,
                  field != .coins || value <= 16_777_216,
                  field != .drawsPerTurn || value <= 99 else {
                throw WorkerFailure.invalid("Invalid map economy edit")
            }
            self.field = field
            self.owner = owner
            self.value = value
        }
        var packet: String { "map_economy:\(owner):\(field.rawValue):\(value)" }
        private struct Expected: Codable {
            let field, owner: String
            let value: Int32
        }
        private struct NativeReceipt: Decodable {
            let command, field, owner: String
            let requested: Int32
            let actual: Int32?
            let status: DemonicMahjongNativeStatus?
        }
        func mutation() throws -> DemonicMahjongMutation {
            makeMutation(context: try JSONEncoder().encode(Expected(field: field.rawValue, owner: owner, value: value)))
        }
        static func recoveryExpectation(_ context: Data) -> DemonicMahjongMutation? {
            guard let expected = try? JSONDecoder().decode(Expected.self, from: context),
                  let request = try? Self(["field": .string(expected.field), "economyOwner": .string(expected.owner),
                                           "value": .integer(Int64(expected.value))]) else { return nil }
            return request.makeMutation(context: context)
        }
        private func makeMutation(context: Data) -> DemonicMahjongMutation {
            DemonicMahjongMutation(method: "set_map_economy", packet: Data(packet.utf8), proofContext: context,
                definiteRefusals: [
                    -10: WorkerFailure.invalid("Invalid native map economy operation"),
                    -20: WorkerFailure("stale_action", "demonicMahjong.issue.matchUnavailable"),
                ],
                admits: { status in
                    guard status.runtimeReady, let row = status.economy?.reading(field) else { return false }
                    return row.owner == owner && (row.minimum...row.maximum).contains(value)
                },
                decode: { data in
                    guard let receipt = try? JSONDecoder().decode(NativeReceipt.self, from: data),
                          receipt.command == "map_economy", receipt.field == field.rawValue,
                          receipt.owner == owner, receipt.requested == value, receipt.actual == value,
                          let status = receipt.status, status.consistent, status.runtimeReady,
                          let row = status.economy?.reading(field), row.owner == owner,
                          row.value == value else { return nil }
                    return .init(status: status, proof: [
                        "owner": owner, "field": field.rawValue, "requested": Int(value), "actual": Int(value),
                    ])
                })
        }
    }
}
