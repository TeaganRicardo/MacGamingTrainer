import Foundation

/// Local profile balances are a different owner from the run. The report
/// carries the exact native owner token; Core returns it with the action.
enum DemonicMahjongProgression {
    enum Currency: String, CaseIterable {
        case merit, essence

        var field: String {
            switch self {
            case .merit: "lowTokenCount"
            case .essence: "premiumTokenCount"
            }
        }
    }

    struct CurrencyRequest {
        let currency: Currency
        let value: Int32
        let owner: String

        init(_ params: BackendFields) throws {
            guard Set(params.keys) == ["currency", "value", "profileOwner"],
                  case .string(let id) = params["currency"], let currency = Currency(rawValue: id),
                  case .string(let owner) = params["profileOwner"], DemonicMahjongProgression.validToken(owner),
                  let raw = params["value"]?.number, let value = Int32(exactly: raw), value >= 0 else {
                throw WorkerFailure.invalid("Invalid profile currency edit.")
            }
            self.currency = currency
            self.value = value
            self.owner = owner
        }

        var packet: String { "currency:\(owner):\(currency.rawValue):\(value)" }

        /// The native result must name the original operation and exact owner;
        /// an independent observation or a cached configured value is not a receipt.
        func confirms(command: String, echoedCurrency: String, owner: String,
                      requested: Int32, actual: Int32, statusOwner: String?, balances: [String: Int32]?) -> Bool {
            command == "currency" && echoedCurrency == currency.rawValue &&
                owner.utf8.elementsEqual(self.owner.utf8) && requested == value && actual == value &&
                statusOwner?.utf8.elementsEqual(self.owner.utf8) == true && balances?[currency.field] == value
        }
    }

    /// The packet uses colons as delimiters. The owner is issued by native code,
    /// never supplied by the user or inferred from a displayed slot index.
    static func validToken(_ token: String) -> Bool {
        token.utf8.count == 32 && token.utf8.allSatisfy {
            (48...57).contains($0) || (97...102).contains($0)
        }
    }

    static func project(_ state: inout WorkbenchState, owner: String?, balances: [String: Int32]?, writable: Bool) {
        let unavailable = WorkbenchState.Text(state.connected ? "demonicMahjong.issue.profileUnavailable" : "demonicMahjong.issue.notConnected")
        let binding: BackendFields? = owner.flatMap { token in
            validToken(token) ? ["profileOwner": .string(token)] : nil
        }
        for currency in Currency.allCases {
            let amount = state.connected ? balances?[currency.field].flatMap { $0 >= 0 ? BackendValue.integer(Int64($0)) : nil } : nil
            let admitted = writable && amount != nil && binding != nil
            state.controls[currency.rawValue] = .init(
                value: amount,
                issue: admitted ? nil : unavailable,
                binding: admitted ? binding : nil
            )
        }
    }
}
