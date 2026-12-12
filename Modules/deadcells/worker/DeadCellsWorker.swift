import Foundation

typealias SelectedWorkerAdapter = DeadCellsWorker

/// Diagnostic command slices only. The shipping worker remains unchanged.
final class DeadCellsWorker: WorkerAdapter {
    private let workshop: DeadCellsWorkshop

    init(dataDirectory: URL) throws {
        let module = WorkerConfiguration.manifestURL.deletingLastPathComponent()
        workshop = try DeadCellsWorkshop(rulesURL: module.appendingPathComponent("backend/workshop/rules.json"))
    }

    func dispatch(_ command: String, params: [String: Any], requestID: String) throws -> WorkerReply {
        switch SelectedWorkerCommand(rawValue: command) {
        case .workshopCatalog: return try workshop.catalog(params)
        case .exportWorkshop: return try workshop.export(params)
        case nil: throw WorkerFailure.invalid("Unknown Dead Cells command")
        default:
            throw WorkerFailure("operation_failed", "host.backend.error.operationFailed",
                                diagnostic: "Dead Cells Swift worker does not implement \(command) yet.")
        }
    }

    func close() {}
}
