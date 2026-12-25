import Foundation

typealias SelectedWorkerAdapter = ReferencePackWorker

/// The smallest Worker with a declared workbench. It has no game: its values
/// live in this process, which is what an offline action needs.
final class ReferencePackWorker: WorkerAdapter {
    private static let limit: Int64 = 9999
    private var enabled = false
    private var gold: Int64 = 100
    private var gifts: Int64 = 0

    init(dataDirectory: URL) throws {}
    func close() {}

    private var workbench: WorkbenchState {
        WorkbenchState(
            connected: false,
            status: .init("referencePack.status.offline"),
            controls: [
                "enabled": .init(value: .bool(enabled), active: false),
                "gold": .init(value: .integer(gold), binding: ["expectedGold": .integer(gold)]),
                "gifts": .init(value: .integer(gifts)),
                "addGold": .init(
                    issue: gold >= Self.limit ? .init("referencePack.issue.full", arguments: [String(Self.limit)]) : nil,
                    binding: ["expectedGold": .integer(gold)]
                ),
            ]
        )
    }

    func response(_ request: WorkerInvocation) throws -> any WorkerResponse {
        switch SelectedWorkerCommand(rawValue: request.command) {
        case .status: break
        case .setEnabled:
            guard case .bool(let value)? = request.params["value"] else { throw WorkerFailure.invalid("value must be a boolean") }
            enabled = value
        case .setGold:
            guard request.params["expectedGold"] == .integer(gold) else {
                throw WorkerFailure("stale_action", "referencePack.error.changed")
            }
            gold = try amount(request.params["value"])
        case .addGold:
            guard request.params["expectedGold"] == .integer(gold) else {
                throw WorkerFailure("stale_action", "referencePack.error.changed")
            }
            gold = min(Self.limit, gold + (try amount(request.params["amount"])))
            gifts += 1
        case .disableAll: enabled = false
        case nil: throw WorkerFailure.invalid("unknown reference-pack command")
        }
        return TypedWorkerReply(body: WorkbenchReport(workbench: workbench), target: .independent)
    }

    private func amount(_ value: BackendValue?) throws -> Int64 {
        guard case .integer(let amount)? = value, (0...Self.limit).contains(amount) else {
            throw WorkerFailure("invalid_value", "referencePack.error.range", arguments: ["0", String(Self.limit)])
        }
        return amount
    }
}
