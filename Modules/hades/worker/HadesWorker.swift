import Foundation

typealias SelectedWorkerAdapter = HadesWorker

/// Diagnostic worker. Shipping sessions still use the Python adapter.
final class HadesWorker: WorkerAdapter {
    private let catalog: HadesCatalog

    init(dataDirectory: URL) throws {
        let module = WorkerConfiguration.manifestURL.deletingLastPathComponent()
        catalog = try HadesCatalog(directory: module.appendingPathComponent("backend"))
    }

    func dispatch(_ command: String, params: [String: Any], requestID: String) throws -> WorkerReply {
        switch SelectedWorkerCommand(rawValue: command) {
        case .catalog: return WorkerReply(try catalog.reply(params))
        case nil: throw WorkerFailure.invalid("Unknown Hades command")
        default:
            throw WorkerFailure("operation_failed", "host.backend.error.operationFailed",
                                diagnostic: "Hades Swift worker does not implement \(command) yet.")
        }
    }

    func close() {}
}
