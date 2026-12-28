import Foundation

typealias SelectedWorkerAdapter = DemonicMahjongWorker

/// Owner-review page only: reads its own examples, never opens the game or a save.
final class DemonicMahjongWorker: WorkerAdapter {
    private let page: WorkbenchState

    init(dataDirectory: URL) throws {
        let resource = WorkerConfiguration.manifestURL.deletingLastPathComponent()
            .appendingPathComponent("planned-state.json")
        page = try JSONDecoder().decode(WorkbenchState.self, from: Data(contentsOf: resource))
    }

    func close() {}

    func response(_ request: WorkerInvocation) throws -> any WorkerResponse {
        switch SelectedWorkerCommand(rawValue: request.command) {
        case .status: return TypedWorkerReply(body: WorkbenchReport(workbench: page), target: .independent)
        case .planned: throw WorkerFailure("not_implemented", "demonicMahjong.issue.planned")
        default: throw WorkerFailure.invalid("Unknown planned command")
        }
    }
}
