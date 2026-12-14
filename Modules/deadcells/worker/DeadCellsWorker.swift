import Foundation

typealias SelectedWorkerAdapter = DeadCellsWorker

/// Diagnostic command slices only. The shipping worker remains unchanged.
final class DeadCellsWorker: WorkerAdapter {
    private let saves: WorkerSave<DeadCellsEditor>
    private let workshop: DeadCellsWorkshop
    private let profiles: ProfileStore
    private let archive: URL
    private var preferences = DeadCellsPreferences()
    private var hasPolledLiveState = false

    init(dataDirectory: URL) throws {
        let home = URL(fileURLWithPath: ProcessInfo.processInfo.environment["HOME"]!, isDirectory: true)
        archive = home.appendingPathComponent("Library/Application Support/Steam/steamapps/common/Dead Cells/res.pak")
        let module = WorkerConfiguration.manifestURL.deletingLastPathComponent()
        let editor = try DeadCellsEditor(directory: module.appendingPathComponent("backend/editor"))
        saves = try WorkerSave(dataDirectory: dataDirectory, codec: editor, provider: DeadCellsSaveProvider())
        workshop = try DeadCellsWorkshop(rulesURL: module.appendingPathComponent("backend/workshop/rules.json"))
        profiles = ProfileStore(root: dataDirectory.appendingPathComponent("profiles"), versions: 1...1,
                                payloadKey: "features", gameID: "deadcells",
                                futureError: { _, _ in
                                    WorkerFailure("profile_unsupported_schema", "deadcells.error.profileNewerFormat")
                                },
                                normalize: DeadCellsPreferences.normalizeProfile)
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
        case .liveState:
            if !params.isEmpty {
                guard params.count == 1, let readOnly = params["readOnly"] as? NSNumber,
                      CFGetTypeID(readOnly) == CFBooleanGetTypeID(), readOnly.boolValue else {
                    throw DeadCellsPreferences.invalid
                }
            }
            hasPolledLiveState = true
            return preferences.observation(live: ["phase": "stopped", "rows": []])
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
                let rows = try profiles.save(name, payload: preferences.desired, shortcuts: params["shortcuts"])
                return WorkerReply(["profiles": rows])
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

    private func diagnostics(profileCount: Int) -> WorkerReply {
        let observation = preferences.observation()
        let checks: [[String: Any]] = [
            ["id": "backend_session", "name": "deadcells.diagnostics.session.name", "ok": true,
             "detail": "deadcells.diagnostics.session.detail"],
            ["id": "game_connection", "name": "deadcells.diagnostics.connection.name", "ok": false,
             "status": "warning", "detail": "deadcells.status.connectionUnavailable"],
            ["id": "profile_store", "name": "deadcells.diagnostics.profileStore.name", "ok": true,
             "detail": "deadcells.diagnostics.profileStore.detail", "detailArguments": [String(profileCount)]],
        ]
        var payload = observation.payload
        payload["diagnostics"] = ["checks": checks, "state": observation.payload]
        return WorkerReply(payload, target: observation.target)
    }

    func close() { saves.editor.close() }
}
