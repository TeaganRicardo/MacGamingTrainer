import Foundation

extension DemonicMahjongProgression.CurrencyRequest {
    private struct Expected: Codable {
        let owner: String
        let currency: String
        let value: Int32
    }

    private struct NativeReceipt: Decodable {
        let command: String
        let owner: String
        let currency: String
        let requested: Int32
        let actual: Int32?
        let status: DemonicMahjongNativeStatus?
    }

    func mutation() throws -> DemonicMahjongMutation {
        let context = try JSONEncoder().encode(Expected(owner: owner, currency: currency.rawValue, value: value))
        return makeMutation(context: context)
    }

    /// Reconstruct only the expected business receipt, never dispatch this
    /// packet on recovery. The exact retained generation and sequence belong
    /// to the shared RuntimeRecoveryJournal.
    static func recoveryExpectation(_ context: Data) -> DemonicMahjongMutation? {
        guard let expected = try? JSONDecoder().decode(Expected.self, from: context),
              let value = try? Self([
                "currency": .string(expected.currency),
                "value": .integer(Int64(expected.value)),
                "profileOwner": .string(expected.owner),
              ]) else { return nil }
        return value.makeMutation(context: context)
    }

    private func makeMutation(context: Data) -> DemonicMahjongMutation {
        DemonicMahjongMutation(
            method: "set_profile_currency",
            packet: Data(packet.utf8),
            proofContext: context,
            definiteRefusals: [
                -10: WorkerFailure.invalid("Invalid native profile currency operation"),
                -20: WorkerFailure("stale_action", "demonicMahjong.issue.profileUnavailable"),
            ],
            admits: { status in
                status.runtimeReady && status.profileConsistent && status.currencyWritable &&
                status.profileOwner?.utf8.elementsEqual(owner.utf8) == true &&
                status.currencies?[currency.field] != nil
            },
            decode: { data in
                guard let receipt = try? JSONDecoder().decode(NativeReceipt.self, from: data),
                      let actual = receipt.actual, let status = receipt.status, status.consistent,
                      status.runtimeReady, status.profileConsistent,
                      confirms(command: receipt.command, echoedCurrency: receipt.currency, owner: receipt.owner,
                               requested: receipt.requested, actual: actual,
                               statusOwner: status.profileOwner, balances: status.currencies) else { return nil }
                return .init(status: status, proof: [
                    "owner": receipt.owner, "currency": receipt.currency,
                    "requested": Int(receipt.requested), "actual": Int(actual),
                ])
            }
        )
    }
}
