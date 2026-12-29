import Foundation

typealias SelectedWorkerAdapter = DemonicMahjongWorker

/// Launch is an ordinary Steam handoff, not an attach or a game-effect receipt.
final class DemonicMahjongWorker: WorkerAdapter {
    private let page: WorkbenchState
    private let target: DemonicMahjongTarget

    init(dataDirectory: URL) throws {
        let manifestURL = WorkerConfiguration.manifestURL
        target = try DemonicMahjongTarget(manifestURL: manifestURL)
        let resource = manifestURL.deletingLastPathComponent()
            .appendingPathComponent("planned-state.json")
        page = try JSONDecoder().decode(WorkbenchState.self, from: Data(contentsOf: resource))
    }

    func close() {}

    func response(_ request: WorkerInvocation) throws -> any WorkerResponse {
        switch SelectedWorkerCommand(rawValue: request.command) {
        case .status:
            let observation = target.status()
            var observed = page
            observed.status = WorkbenchState.Text("demonicMahjong.status." + observation.rawValue)
            observed.gameVersion = observation == .verified ? target.version : nil
            return TypedWorkerReply(body: WorkbenchReport(workbench: observed), target: .observation)
        case .launch:
            guard request.params.isEmpty else { throw WorkerFailure.invalid("Launch takes no parameters") }
            try target.launcher.open()
            return TypedWorkerReply(body: WorkbenchReport(workbench: page), target: .observation)
        case .planned: throw WorkerFailure("not_implemented", "demonicMahjong.issue.planned")
        default: throw WorkerFailure.invalid("Unknown command")
        }
    }
}
