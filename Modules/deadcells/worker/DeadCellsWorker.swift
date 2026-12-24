import Foundation

typealias SelectedWorkerAdapter = DeadCellsWorker

/// Shipping native Swift worker for Dead Cells over the Direct route (#1724).
final class DeadCellsWorker: WorkerAdapter {
    private let saves: WorkerSave<DeadCellsEditor>
    private let workshop: DeadCellsWorkshop
    private let profiles: ProfileStore
    private let archive: URL
    private var preferences = DeadCellsPreferences()
    private var hasPolledLiveState = false
    private let live: (any DeadCellsLiveRoute)?
    private let controller: DeadCellsLiveController?

    convenience init(dataDirectory: URL) throws {
        #if canImport(Darwin)
        try self.init(dataDirectory: dataDirectory, live: try DeadCellsDirectRoute(dataDirectory: dataDirectory))
        #else
        try self.init(dataDirectory: dataDirectory, live: nil)
        #endif
    }

    init(dataDirectory: URL, live: (any DeadCellsLiveRoute)?) throws {
        self.live = live
        let home = URL(fileURLWithPath: ProcessInfo.processInfo.environment["HOME"]!, isDirectory: true)
        let pak = home.appendingPathComponent("Library/Application Support/Steam/steamapps/common/Dead Cells/res.pak")
        archive = pak
        controller = live.map { route in
            DeadCellsLiveController(route: route) { try DeadCellsLiveCatalog.read(pak) }
        }
        let module = WorkerConfiguration.manifestURL.deletingLastPathComponent()
        let editor = try DeadCellsEditor(directory: module.appendingPathComponent("data/editor"))
        saves = try WorkerSave(dataDirectory: dataDirectory, codec: editor, provider: DeadCellsSaveProvider())
        workshop = try DeadCellsWorkshop(rulesURL: module.appendingPathComponent("data/workshop/rules.json"))
        profiles = ProfileStore(root: dataDirectory.appendingPathComponent("profiles"), versions: 1...1,
                                payloadKey: "features", gameID: "deadcells",
                                futureError: { _, _ in
                                    WorkerFailure("profile_unsupported_schema", "deadcells.error.profileNewerFormat")
                                },
                                normalize: DeadCellsPreferences.normalizeProfile)
    }

    private struct DetachedStatus: Codable {
        let connected: Bool
        let desired: BackendFields
    }

    private struct OfflineProfileReceipt: WorkerResponse {
        struct Body: Codable {
            let profiles: [BackendProfileEntry]
            let shortcuts: BackendFields?
            let desired: BackendFields?
            let profileRecoveryPath: String?
        }

        let reply: WorkerReply

        func encode(id: String, identity: BackendProtocolExpectation) throws -> Data {
            let payload = reply.payload
            guard let rows = payload["profiles"] as? [[String: Any]] else { throw BackendStorageError.malformed }
            let profiles = try rows.map { row -> BackendProfileEntry in
                guard let id = row["id"] as? String, let name = row["name"] as? String,
                      let updatedAt = row["updatedAt"] as? String else { throw BackendStorageError.malformed }
                return BackendProfileEntry(id: id, name: name, updatedAt: updatedAt,
                    newerSchemaVersion: row["newerSchemaVersion"] as? String,
                    newerPayloadVersion: row["newerPayloadVersion"] as? String,
                    shortcuts: try (row["shortcuts"] as? [String: Any])?.mapValues(BackendValue.init))
            }
            let body = Body(profiles: profiles, shortcuts: try (payload["shortcuts"] as? [String: Any])?.mapValues(BackendValue.init),
                            desired: try (payload["desired"] as? [String: Any])?.mapValues(BackendValue.init),
                            profileRecoveryPath: payload["profileRecoveryPath"] as? String)
            return try TypedWorkerReply(body: body, target: BackendTargetScope(evidence: reply.target)).encode(id: id, identity: identity)
        }
    }

    private struct OfflineDiagnosticReceipt: WorkerResponse {
        struct Body: Codable {
            let connected: Bool
            let desired: BackendFields
            let diagnostics: IdentifiedWorkerDiagnosticReport<DetachedStatus>
        }

        let reply: WorkerReply

        func encode(id: String, identity: BackendProtocolExpectation) throws -> Data {
            let outer = reply.payload
            guard let report = outer["diagnostics"] as? [String: Any],
                  let state = report["state"] as? [String: Any],
                  let rows = report["checks"] as? [[String: Any]] else { throw CocoaError(.fileReadCorruptFile) }

            func status(_ fields: [String: Any]) throws -> DetachedStatus {
                guard let connected = fields["connected"] as? Bool,
                      let desired = fields["desired"] as? [String: Any] else { throw CocoaError(.fileReadCorruptFile) }
                return DetachedStatus(connected: connected, desired: try desired.mapValues(BackendValue.init))
            }
            let checks = try rows.map { row -> BackendDiagnosticCheck in
                guard let id = row["id"] as? String, let name = row["name"] as? String,
                      let ok = row["ok"] as? Bool, let detail = row["detail"] as? String else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                return BackendDiagnosticCheck(id: id, name: name, nameArguments: row["nameArguments"] as? [String],
                    ok: ok, detail: detail, detailArguments: row["detailArguments"] as? [String], status: row["status"] as? String)
            }
            let observation = try status(outer)
            let body = Body(connected: observation.connected, desired: observation.desired,
                            diagnostics: IdentifiedWorkerDiagnosticReport(checks: checks, state: try status(state), identity: identity))
            return try TypedWorkerReply(body: body, target: BackendTargetScope(evidence: reply.target)).encode(id: id, identity: identity)
        }
    }

    func response(_ request: WorkerInvocation) throws -> any WorkerResponse {
        if request.command.hasPrefix("core.save.") {
            return try saves.service.managementReply(request.command, fields: request.params)
        }
        if request.command == SelectedWorkerCommand.status.rawValue {
            let status = try DetachedStatus(connected: false, desired: preferences.desired.mapValues(BackendValue.init))
            return TypedWorkerReply(body: status, target: .observation)
        }
        let params = request.moduleParameters()
        if let action = SelectedWorkerCommand(rawValue: request.command) {
            switch action {
            case .listProfiles, .saveProfile, .loadProfile, .deleteProfile:
                // Conversion occurs after dispatch so an encoding error cannot
                // turn a committed profile write into an ordinary refusal.
                return OfflineProfileReceipt(reply: try profileCommand(action, params))
            case .diagnostics:
                return OfflineDiagnosticReceipt(reply: try profileCommand(action, params))
            default: break
            }
        }
        return try dispatch(request.command, params: params, requestID: request.id).wireResponse
    }

    func dispatch(_ command: String, params: [String: Any], requestID: String) throws -> WorkerReply {
        if command.hasPrefix("core.save.") || command.hasPrefix("save_editor_") {
            do {
                return WorkerReply(try saves.dispatch(command, params: params))
            } catch let failure as WorkerFailure where command == SelectedWorkerCommand.saveEditorTarget.rawValue
                && failure.presentation == "host.backend.error.invalidRequest" {
                // Match the module's target-selection error without remapping workspace or recovery failures.
                throw WorkerFailure("invalid_value", "deadcells.error.invalidValue")
            }
        }
        guard let action = SelectedWorkerCommand(rawValue: command) else {
            throw WorkerFailure("invalid_command", "deadcells.error.invalidCommand")
        }
        switch action {
        case .status: return preferences.observation()
        case .setDesired: return try preferences.set(params)
        case .liveState, .liveObserve:
            if !params.isEmpty {
                guard action == .liveState, params.count == 1, let readOnly = params["readOnly"] as? NSNumber,
                      CFGetTypeID(readOnly) == CFBooleanGetTypeID(), readOnly.boolValue else {
                    throw DeadCellsPreferences.invalid
                }
            }
            hasPolledLiveState = true
            guard let controller else { return preferences.observation(live: ["phase": "stopped", "rows": []]) }
            return try controller.dispatch(command, params: params, requestID: requestID, preferences: &preferences)
        case .liveLaunch, .liveApplyPreferences, .liveSet, .liveDisable, .liveEncounter, .liveMutation,
             .liveResetMutations, .liveGrantRune, .liveCompleteCollector, .liveBlueprintDiscovery, .liveAffix,
             .liveAddScroll, .liveRefillFlasks, .liveRefreshShop, .liveRestockShop, .liveGearLevel,
             .liveGearQuality, .liveReforge, .liveSpawnEquipment, .liveOutfit, .liveHead, .liveMakeLegendary:
            guard let controller else {
                throw WorkerFailure("operation_failed", "host.backend.error.operationFailed",
                                    diagnostic: "Dead Cells Swift worker does not implement \(command) yet.")
            }
            return try controller.dispatch(command, params: params, requestID: requestID, preferences: &preferences)
        case .restoreDesired:
            // Only a fresh worker can be seeded. Even a stopped observation starts the session.
            guard !hasPolledLiveState else { throw DeadCellsPreferences.invalid }
            return try preferences.restore(params)
        case .disableAll: return preferences.commit(DeadCellsPreferences.defaults)
        case .listProfiles, .saveProfile, .loadProfile, .deleteProfile, .diagnostics:
            return try profileCommand(action, params)
        case .itemDescriptionCatalog:
            guard params.isEmpty else { throw WorkerFailure("invalid_command", "deadcells.error.invalidCommand") }
            return WorkerReply(["itemDescriptions": try DeadCellsDescriptions.read(archive)])
        case .workshopCatalog: return try workshop.catalog(params)
        case .exportWorkshop: return try workshop.export(params)
        default:
            throw WorkerFailure("operation_failed", "host.backend.error.operationFailed",
                                diagnostic: "Dead Cells Swift worker does not implement \(command) yet.")
        }
    }

    private func profileCommand(_ action: SelectedWorkerCommand, _ params: [String: Any]) throws -> WorkerReply {
        let name = params["name"]
        do {
            switch action {
            case .listProfiles: return WorkerReply(["profiles": try profiles.list()])
            case .saveProfile:
                let saved = try profiles.save(name, payload: preferences.desired, shortcuts: params["shortcuts"],
                                              repairingCorruptJSON: true)
                var fields: [String: Any] = ["profiles": saved.profiles]
                fields["profileRecoveryPath"] = saved.recovery?.path
                return WorkerReply(fields)
            case .loadProfile:
                let record = try profiles.load(name)
                // An inventory error must leave the committed intent intact.
                let rows = try profiles.list()
                return preferences.commit(record["features"] as! [String: Any],
                    metadata: ["shortcuts": record["shortcuts"]!, "profiles": rows])
            case .deleteProfile: return WorkerReply(["profiles": try profiles.delete(name)])
            case .diagnostics: return diagnostics(profileCount: try profiles.list().count)
            default: preconditionFailure("Not a profile request")
            }
        } catch let failure as WorkerFailure {
            throw failure
        } catch ProfileFailure.invalidName {
            throw WorkerFailure("profile_invalid", "deadcells.error.profileInvalid")
        } catch ProfileFailure.invalidShortcuts {
            throw DeadCellsPreferences.invalid
        } catch ProfileFailure.notFound {
            throw WorkerFailure("profile_not_found", "deadcells.error.profileNotFound")
        } catch is BackendStorageError {
            throw WorkerFailure("profile_read_failed", "deadcells.error.profileReadFailed")
        } catch {
            let writing = action == .saveProfile || action == .deleteProfile
            throw WorkerFailure(writing ? "profile_write_failed" : "profile_read_failed",
                                writing ? "deadcells.error.profileWriteFailed" : "deadcells.error.profileReadFailed",
                                diagnostic: String(describing: error))
        }
    }

    func stateForError() -> WorkerErrorObservation? { moduleErrorState()?.errorObservation }

    private func moduleErrorState() -> WorkerReply? {
        controller?.stateForError()
    }

    #if canImport(Darwin)
    static func helper(_ mode: String) -> Int32 {
        if mode == DeadCellsDirect.mode { return DeadCellsDirect.serve() }
        // The owner's hand-run Direct test (evidence/direct-live-test.md). Not a product route.
        if mode.hasPrefix(DeadCellsLiveTest.prefix) { return DeadCellsLiveTest.run(mode) }
        return 64
    }
    #endif

    private func diagnostics(profileCount: Int) -> WorkerReply {
        let observation = preferences.observation()
        let connection = controller?.connectionDiagnostics
            ?? (ok: false, status: "warning", detail: "deadcells.status.connectionUnavailable")
        var connectionCheck: [String: Any] = [
            "id": "game_connection", "name": "deadcells.diagnostics.connection.name",
            "ok": connection.ok, "detail": connection.detail,
        ]
        if let status = connection.status { connectionCheck["status"] = status }
        let checks: [[String: Any]] = [
            ["id": "backend_session", "name": "deadcells.diagnostics.session.name", "ok": true,
             "detail": "deadcells.diagnostics.session.detail"],
            connectionCheck,
            ["id": "profile_store", "name": "deadcells.diagnostics.profileStore.name", "ok": true,
             "detail": "deadcells.diagnostics.profileStore.detail", "detailArguments": [String(profileCount)]],
        ]
        var payload = observation.payload
        payload["diagnostics"] = ["checks": checks, "state": observation.payload]
        return WorkerReply(payload, target: observation.target)
    }

    func recoverOutcome(requestID: String) throws -> Bool {
        guard let live else { return false }
        return try live.recoverOutcome(requestID: requestID)
    }

    func close() {
        if let controller {
            controller.close()
        } else {
            live?.close()
        }
        saves.editor.close()
    }
}
