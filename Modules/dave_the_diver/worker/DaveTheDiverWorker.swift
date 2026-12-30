import Foundation

typealias SelectedWorkerAdapter = DaveTheDiverWorker

final class DaveTheDiverWorker: WorkerAdapter {
    private let diagnosticReport = WorkerDiagnosticsReport()
    private let live: DaveLive
    private let saves: CoreSaveService
    private var packProjection: DavePackProjection?

    init(dataDirectory: URL) throws {
        live = try DaveLive(directory: dataDirectory)
        saves = try CoreSaveService(dataDirectory: dataDirectory, provider: DaveTheDiverSaves())
        let manifest = WorkerConfiguration.manifestURL
        if try BackendFiles.moduleManifest(at: manifest)["packSchemaVersion"] != nil {
            let resource = manifest.deletingLastPathComponent().appendingPathComponent("dave_the_diver.item_catalog.json")
            packProjection = try DavePackProjection(resource: resource)
        }
    }

    func response(_ request: WorkerInvocation) throws -> any WorkerResponse {
        if request.command.hasPrefix("core.save.") {
            return try saves.managementReply(request.command, fields: request.params)
        }
        var reply: WorkerReply
        do {
            reply = try dispatch(request.command, params: request.moduleParameters(), requestID: request.id,
                                 connectBy: request.replyDeadline(timeout: SelectedWorkerCommand.connect.timeout))
        } catch let failure as WorkerFailure {
            // The old page asked for status after these definite refusals. Ask
            // through the error's actual workbench report, not another game
            // operation inside the refused request or any idle timer.
            if failure.code == "not_ready" || failure.code == "settings_unavailable" {
                packProjection?.observeDefiniteRefusal()
            }
            throw failure
        }
        if let report = packProjection?.workbench(live.packEvidence, command: SelectedWorkerCommand(rawValue: request.command),
                                                   receipt: reply, params: request.params) {
            var payload = reply.payload
            payload["workbench"] = report.mapValues(\.foundation)
            reply = WorkerReply(payload, target: reply.target)
        }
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
                  params.isEmpty || [.setFeature, .setValue, .setLock, .setGameSpeed, .setMultiplier, .setItemCount,
                                      .waterCrops, .ripenCrops, .breedFish].contains(action) else {
                throw WorkerFailure.invalid("Unsupported command or parameters.")
            }
            switch action {
            case .localDisconnect, .localDisableAll, .localQuit:
                return try live.localCleanup(reset: action != .localDisconnect)
            case .prepare, .restore: return try live.prepare(restore: action == .restore)
            case .launch: return try live.launch()
            case .connect: return try live.connect(until: deadline)
            // Pack 1.0.0 advertised this read on module protocol 4. Keep it
            // callable without a save scan while disconnected. The Workbench
            // refreshes with status and never schedules scene polls.
            case .observeScene: return live.observeScene()
            case .resetDesired: return try live.resetDesired()
            case .observeItems: return try live.observeItems()
            case .disconnect, .disableAll, .quit, .setFeature, .setValue, .setLock, .setGameSpeed, .setMultiplier,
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

    func stateForError() -> WorkerErrorObservation? {
        guard packProjection != nil else { return nil }
        let evidence = live.packEvidence
        let receipt = WorkerReply([:], scope: evidence.observedPID.map { .process(Int($0)) } ?? .observation)
        guard let report = packProjection?.workbench(evidence, command: nil, receipt: receipt) else { return nil }
        return WorkerErrorObservation(fields: ["workbench": .object(report)], target: BackendTargetScope(evidence: receipt.target))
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
