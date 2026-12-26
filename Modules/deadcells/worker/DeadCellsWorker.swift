import CoreFoundation
import Foundation

typealias SelectedWorkerAdapter = DeadCellsWorker

/// Shipping native Swift worker for Dead Cells over the Direct route (#1724).
final class DeadCellsWorker: WorkerAdapter {
    private let diagnosticReport = WorkerDiagnosticsReport()
    private let saves: WorkerSave<DeadCellsEditor>
    private let workshop: DeadCellsWorkshop
    private let profiles: ProfileStore
    private let archive: () -> URL
    private let packSession: DeadCellsPackSession?
    private var preferences = DeadCellsPreferences()
    private var hasPolledLiveState = false
    let live: (any DeadCellsLiveRoute)?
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
        let manifest = try BackendFiles.moduleManifest(at: WorkerConfiguration.manifestURL)
        let appID = manifest["steamAppId"] as? String ?? ""
        // The player can install or move the game while the worker runs.
        let archive = { SteamBundleInstall.file("res.pak", home: home, appID: appID, directory: "Dead Cells") }
        self.archive = archive
        packSession = manifest["packSchemaVersion"] == nil ? nil : DeadCellsPackSession { try DeadCellsDescriptions.read(archive()) }
        controller = live.map { route in
            DeadCellsLiveController(route: route) { try DeadCellsLiveCatalog.read(archive()) }
        }
        let module = WorkerConfiguration.manifestURL.deletingLastPathComponent()
        let editor = try DeadCellsEditor(directory: module.appendingPathComponent("data/editor"))
        saves = try WorkerSave(dataDirectory: dataDirectory, codec: editor, provider: DeadCellsSaveProvider())
        workshop = try DeadCellsWorkshop(rulesURL: module.appendingPathComponent("data/workshop/rules.json"))
        profiles = ProfileStore(root: dataDirectory.appendingPathComponent("profiles"), versions: 1...2,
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
            let profiles: [BackendProfileEntry]?
            let profileBytes: String?
            let shortcuts: BackendFields?
            let desired: BackendFields?
            let profileRecoveryPath: String?
        }

        let reply: WorkerReply

        func encode(id: String, identity: BackendProtocolExpectation) throws -> Data {
            let payload = reply.payload
            if let bytes = payload["profileBytes"] as? String {
                let body = Body(profiles: nil, profileBytes: bytes, shortcuts: nil, desired: nil, profileRecoveryPath: nil)
                return try TypedWorkerReply(body: body, target: BackendTargetScope(evidence: reply.target)).encode(id: id, identity: identity)
            }
            guard let rows = payload["profiles"] as? [[String: Any]] else { throw BackendStorageError.malformed }
            let profiles = try rows.map { row -> BackendProfileEntry in
                guard let id = row["id"] as? String, let name = row["name"] as? String,
                      let updatedAt = row["updatedAt"] as? String else { throw BackendStorageError.malformed }
                return BackendProfileEntry(id: id, name: name, updatedAt: updatedAt,
                    newerSchemaVersion: row["newerSchemaVersion"] as? String,
                    newerPayloadVersion: row["newerPayloadVersion"] as? String,
                    shortcuts: try (row["shortcuts"] as? [String: Any])?.mapValues(BackendValue.init))
            }
            let body = Body(profiles: profiles, profileBytes: nil,
                            shortcuts: try (payload["shortcuts"] as? [String: Any])?.mapValues(BackendValue.init),
                            desired: try (payload["desired"] as? [String: Any])?.mapValues(BackendValue.init),
                            profileRecoveryPath: payload["profileRecoveryPath"] as? String)
            return try TypedWorkerReply(body: body, target: BackendTargetScope(evidence: reply.target)).encode(id: id, identity: identity)
        }
    }

    func response(_ request: WorkerInvocation) throws -> any WorkerResponse {
        if request.command.hasPrefix("core.save.") {
            return try saves.service.managementReply(request.command, fields: request.params)
        }
        if let packSession {
            if request.command.hasPrefix("pack_") {
                return try packSession.perform(request, controller: controller, prefs: &preferences).wireResponse
            }
            // Built-in frontend commands remain for the bundled Worker only.
            // Pack live actions must carry their rendered owner binding.
            guard !request.command.hasPrefix("live_"),
                  !["status", "set_desired", "restore_desired", "disable_all"].contains(request.command) else {
                throw WorkerFailure("invalid_command", "deadcells.error.invalidCommand")
            }
        }
        if request.command == SelectedWorkerCommand.status.rawValue {
            let status = try DetachedStatus(connected: false, desired: preferences.desired.mapValues(BackendValue.init))
            return TypedWorkerReply(body: status, target: .observation)
        }
        let params = request.moduleParameters()
        if let action = SelectedWorkerCommand(rawValue: request.command) {
            switch action {
            case .listProfiles, .saveProfile, .loadProfile, .deleteProfile, .manageNewerProfile:
                // Conversion occurs after dispatch so an encoding error cannot
                // turn a committed profile write into an ordinary refusal.
                let reply = try profileCommand(action, params)
                if action == .loadProfile, let packSession {
                    return packSession.loadedProfile(reply, prefs: preferences).wireResponse
                }
                return OfflineProfileReceipt(reply: reply)
            case .diagnostics:
                return MixedWorkerManagementResponse(reply: try profileCommand(action, params), layout: .diagnostics)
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
        case .listProfiles, .saveProfile, .loadProfile, .deleteProfile, .manageNewerProfile, .diagnostics:
            return try profileCommand(action, params)
        case .itemDescriptionCatalog:
            guard params.isEmpty else { throw WorkerFailure("invalid_command", "deadcells.error.invalidCommand") }
            return WorkerReply(["itemDescriptions": try DeadCellsDescriptions.read(archive())])
        case .workshopCatalog: return try workshop.catalog(params)
        case .exportWorkshop: return try workshop.export(params)
        default:
            throw WorkerFailure("operation_failed", "host.backend.error.operationFailed",
                                diagnostic: "Dead Cells Swift worker does not implement \(command) yet.")
        }
    }

    private static let profileErrors = ProfileCommandErrorMap(
        invalidName: { _, _ in WorkerFailure("profile_invalid", "deadcells.error.profileInvalid") },
        invalidShortcuts: DeadCellsPreferences.invalid,
        notFound: { _, _ in WorkerFailure("profile_not_found", "deadcells.error.profileNotFound") },
        unsupportedSchema: { _, _ in
            // Valid future envelopes already throw `futureError` as a WorkerFailure;
            // raw unsupportedVersion errors here come from decode() (e.g. corrupt repair checks).
            WorkerFailure("profile_read_failed", "deadcells.error.profileReadFailed")
        },
        malformed: WorkerFailure("profile_read_failed", "deadcells.error.profileReadFailed"),
        invalidPayload: WorkerFailure("profile_read_failed", "deadcells.error.profileReadFailed",
                                      diagnostic: "Profile feature value is invalid"),
        fallback: { error, writing in
            WorkerFailure(writing ? "profile_write_failed" : "profile_read_failed",
                          writing ? "deadcells.error.profileWriteFailed" : "deadcells.error.profileReadFailed",
                          diagnostic: String(describing: error))
        }
    )

    private func profileCommand(_ action: SelectedWorkerCommand, _ params: [String: Any]) throws -> WorkerReply {
        if action == .diagnostics {
            return try ProfileCommands.translate(action: .list, params: params, errors: Self.profileErrors) {
                diagnostics(profileCount: try profiles.list().count)
            }
        }
        let mapped: ProfileCommandAction
        switch action {
        case .listProfiles: mapped = .list
        case .saveProfile: mapped = .save
        case .loadProfile: mapped = .load
        case .deleteProfile: mapped = .delete
        case .manageNewerProfile: mapped = .manageNewer
        default: preconditionFailure("Not a profile request")
        }
        var committedReply: WorkerReply?
        let payload = try ProfileCommands.run(
            action: mapped,
            params: params,
            store: profiles,
            errors: Self.profileErrors,
            repairingCorruptJSON: true,
            savePayload: { preferences.desired },
            loadResult: { record in
                // An inventory error must leave the committed intent intact.
                let rows = try profiles.list()
                committedReply = preferences.commit(record["features"] as! [String: Any],
                                                      metadata: ["shortcuts": record["shortcuts"]!, "profiles": rows])
                return [:]
            }
        )
        return committedReply ?? WorkerReply(payload)
    }

    func stateForError() -> WorkerErrorObservation? {
        let reply = moduleErrorState()
        if let packSession { return packSession.errorState(reply, prefs: preferences) }
        return reply?.errorObservation
    }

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
        var checks: [[String: Any]] = [
            ["id": "backend_session", "name": "deadcells.diagnostics.session.name", "ok": true,
             "detail": "deadcells.diagnostics.session.detail"],
            connectionCheck,
            ["id": "profile_store", "name": "deadcells.diagnostics.profileStore.name", "ok": true,
             "detail": "deadcells.diagnostics.profileStore.detail", "detailArguments": [String(profileCount)]],
        ]
        // Preferences are already validated by the Worker: present these
        // reported targets without requiring Host knowledge of the game.
        if let speed = preferences.desired["gameSpeed"] as? Double {
            checks[1]["detailPresentation"] = WorkerDiagnosticsReport.presentation(
                "deadcells.diagnostics.connection.speedTarget", [WorkerDiagnosticsReport.localized(connection.detail), WorkerDiagnosticsReport.factor(speed)])
        }
        let targets = ["movementSpeed", "damageMultiplier", "cellsMultiplier"].compactMap {
            (preferences.desired[$0] as? NSNumber).map { WorkerDiagnosticsReport.factor($0.doubleValue) }
        }
        if targets.count == 3 {
            checks[2]["detailPresentation"] = WorkerDiagnosticsReport.presentation(
                "deadcells.diagnostics.profileStore.multiplierTargets", [WorkerDiagnosticsReport.text(String(profileCount))] + targets)
        }
        var payload = observation.payload
        payload["diagnostics"] = diagnosticReport.make(checks: checks, state: observation.payload)
        return WorkerReply(payload, target: observation.target)
    }

    func recoverOutcome(requestID: String) throws -> Bool {
        guard let live else { return false }
        return try live.recoverOutcome(requestID: requestID)
    }

    func configureSessionIdentity(_ identity: BackendProtocolExpectation) {
        diagnosticReport.configure(identity: identity)
    }

    func makeLifecycleObserver(emit: @escaping (UUID, UInt64, BackendLifecycleSignal) -> Void) -> (any WorkerLifecycleObserver)? {
        live?.makeLifecycleObserver(emit: emit)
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
