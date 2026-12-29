import Foundation

typealias SelectedWorkerAdapter = DemonicMahjongWorker

/// Launch is an ordinary Steam handoff, not an attach or a game-effect receipt.
final class DemonicMahjongWorker: WorkerAdapter {
    private let page: WorkbenchState
    private let launcher: WorkerSteamLaunch

    init(dataDirectory: URL) throws {
        let manifestURL = WorkerConfiguration.manifestURL
        let manifest = try BackendFiles.moduleManifest(at: manifestURL)
        guard let target = manifest["targetApplication"] as? [String: Any] else { throw BackendTargetError.invalidManifest }
        launcher = try WorkerSteamLaunch(manifest: manifest, probe: BackendTargetProbe(targetApplication: target))
        let resource = manifestURL.deletingLastPathComponent()
            .appendingPathComponent("planned-state.json")
        page = try JSONDecoder().decode(WorkbenchState.self, from: Data(contentsOf: resource))
    }

    func close() {}

    func response(_ request: WorkerInvocation) throws -> any WorkerResponse {
        switch SelectedWorkerCommand(rawValue: request.command) {
        case .status: return TypedWorkerReply(body: WorkbenchReport(workbench: page), target: .independent)
        case .launch:
            guard request.params.isEmpty else { throw WorkerFailure.invalid("Launch takes no parameters") }
            try launcher.open()
            return TypedWorkerReply(body: WorkbenchReport(workbench: page), target: .observation)
        case .planned: throw WorkerFailure("not_implemented", "demonicMahjong.issue.planned")
        default: throw WorkerFailure.invalid("Unknown command")
        }
    }
}
