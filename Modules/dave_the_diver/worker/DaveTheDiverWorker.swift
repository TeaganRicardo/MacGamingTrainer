import Foundation

typealias SelectedWorkerAdapter = DaveTheDiverWorker

final class DaveTheDiverWorker: WorkerAdapter {
    private let saves: CoreSaveService

    init(dataDirectory: URL) throws {
        saves = try CoreSaveService(dataDirectory: dataDirectory, provider: DaveTheDiverSaves())
    }

    func dispatch(_ command: String, params: [String: Any], requestID: String) throws -> WorkerReply {
        do {
            if command.hasPrefix("core.save.") {
                return WorkerReply(try saves.manage(command, params: params))
            }
            guard let action = SelectedWorkerCommand(rawValue: command), params.isEmpty else {
                throw WorkerFailure.invalid("Unsupported command or parameters.")
            }
            let checks = DaveTheDiverSaves.inventory(try saves.resolve())
            switch action {
            case .status:
                return WorkerReply(["connected": false, "saveSources": checks])
            case .diagnostics:
                return WorkerReply(["connected": false, "diagnostics": ["checks": checks]])
            }
        } catch let error as SaveFailure {
            throw WorkerFailure(error.code, error.presentation, diagnostic: error.description,
                                arguments: error.recoveryPath.map { [$0] } ?? [], recoveryPath: error.recoveryPath)
        }
    }

    func close() {}
}
