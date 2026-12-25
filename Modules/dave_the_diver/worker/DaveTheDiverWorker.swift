import Foundation

typealias SelectedWorkerAdapter = DaveTheDiverWorker

final class DaveTheDiverWorker: WorkerAdapter {
    private let diagnosticReport = WorkerDiagnosticsReport()
    private let live: DaveLive
    private let saves: CoreSaveService

    init(dataDirectory: URL) throws {
        live = try DaveLive(directory: dataDirectory)
        saves = try CoreSaveService(dataDirectory: dataDirectory, provider: DaveTheDiverSaves())
    }

    func response(_ request: WorkerInvocation) throws -> any WorkerResponse {
        if request.command.hasPrefix("core.save.") {
            return try saves.managementReply(request.command, fields: request.params)
        }
        let reply = try dispatch(request.command, params: request.moduleParameters(), requestID: request.id,
                                 connectBy: request.replyDeadline(timeout: SelectedWorkerCommand.connect.timeout))
        if request.command == SelectedWorkerCommand.diagnostics.rawValue {
            return MixedWorkerManagementResponse(reply: reply, layout: .diagnostics)
        }
        return reply.wireResponse
    }

    func dispatch(_ command: String, params: [String: Any], requestID: String,
                  connectBy deadline: ContinuousClock.Instant) throws -> WorkerReply {
        do {
            if command.hasPrefix("core.save.") {
                return WorkerReply(try saves.managementResult(command, fields: params.mapValues(BackendValue.init)))
            }
            guard let action = SelectedWorkerCommand(rawValue: command),
                  params.isEmpty || [.setFeature, .setValue, .setLock, .setGameSpeed, .setMultiplier, .setItemCount].contains(action) else {
                throw WorkerFailure.invalid("Unsupported command or parameters.")
            }
            switch action {
            case .prepare, .restore: return try live.prepare(restore: action == .restore)
            case .launch: return try live.launch()
            case .connect: return try live.connect(until: deadline)
            case .observeScene: return live.observeScene()
            case .resetDesired: return try live.resetDesired()
            case .observeItems: return try live.observeItems()
            case .disconnect, .disableAll, .setFeature, .setValue, .setLock, .setGameSpeed, .setMultiplier,
                 .setItemCount, .waterCrops, .ripenCrops, .breedFish:
                return try live.change(action, params: params, requestID: requestID)
            case .status, .diagnostics:
                let checks = DaveTheDiverSaves.inventory(try saves.resolve())
                let status = live.status()
                var payload = status.payload
                if action == .diagnostics {
                    var state = payload
                    state.removeValue(forKey: "pid")
                    payload["diagnostics"] = diagnosticReport.make(checks: checks, state: state)
                } else {
                    payload["saveSources"] = checks
                }
                return WorkerReply(payload, target: status.target)
            }
        } catch let error as SaveFailure {
            throw WorkerFailure(error.code, error.presentation, diagnostic: error.description,
                                arguments: error.recoveryPath.map { [$0] } ?? [], recoveryPath: error.recoveryPath)
        }
    }

    func recoverOutcome(requestID: String) throws -> Bool {
        try live.recoverOutcome(requestID: requestID)
    }

    func configureSessionIdentity(_ identity: BackendProtocolExpectation) {
        diagnosticReport.configure(identity: identity)
    }

    func close() { live.close() }

    static func helper(_ mode: String) -> Int32 {
        mode == DaveDirectBootstrap.mode ? DaveDirectBootstrap.serve() : 64
    }
}
