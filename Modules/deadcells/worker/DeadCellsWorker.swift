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
    private let live: (any DeadCellsLiveRoute)?
    private var errorState: WorkerReply?

    // No live route until the Direct switch (#1359, #1513): the product keeps
    // the launch-time overlay. A Direct session build supplies one here.
    convenience init(dataDirectory: URL) throws {
        try self.init(dataDirectory: dataDirectory, live: nil)
    }

    init(dataDirectory: URL, live: (any DeadCellsLiveRoute)?) throws {
        self.live = live
        let home = URL(fileURLWithPath: ProcessInfo.processInfo.environment["HOME"]!, isDirectory: true)
        archive = home.appendingPathComponent("Library/Application Support/Steam/steamapps/common/Dead Cells/res.pak")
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
            guard let live else { return preferences.observation(live: ["phase": "stopped", "rows": []]) }
            return reply(try live.observe())
        case .liveSet where live != nil:
            guard params.count == 2, let field = params["field"] as? String,
                  let write = Self.liveWrite(field, params["value"]) else { throw DeadCellsPreferences.invalid }
            do { return reply(try live!.set(write)) }
            catch let stale as DeadCellsLiveStale {
                errorState = reply(.ready(pid: stale.pid, receipt: stale.receipt))
                throw WorkerFailure("stale_run", "deadcells.live.staleRun")
            }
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

    /// The plain fields the Direct consumer writes, typed as fields.py
    /// validates them: whole gold, game time in seconds, a Boolean freeze.
    private static func liveWrite(_ field: String, _ raw: Any?) -> DeadCellsLiveWrite? {
        guard let number = raw as? NSNumber else { return nil }
        let boolean = CFGetTypeID(number) == CFBooleanGetTypeID()
        switch field {
        case "money": return BackendFiles.integer(number).flatMap(DeadCellsLiveWrite.money)
        case "gameTimeS": return boolean ? nil : DeadCellsLiveWrite.gameTime(number.doubleValue)
        case "stopGameTime": return boolean ? DeadCellsLiveWrite.stopGameTime(number.boolValue) : nil
        default: return nil
        }
    }

    /// Only what the game reported. A run is the only connected state.
    private func reply(_ read: DeadCellsLiveRead) -> WorkerReply {
        switch read {
        case .stopped: return preferences.observation(live: ["phase": "stopped", "rows": []])
        case .waiting(let pid): return preferences.observation(live: ["phase": "waiting", "pid": Int(pid), "rows": []])
        case .ready(let pid, let receipt):
            return WorkerReply(["live": receipt.live(pid: pid), "connected": true, "desired": preferences.desired],
                               target: ["kind": "process", "pid": Int(pid)])
        }
    }

    func stateForError() -> WorkerReply? {
        defer { errorState = nil }
        return errorState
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

    func close() {
        live?.close()
        saves.editor.close()
    }
}
