import Foundation

typealias SelectedWorkerAdapter = HadesWorker

/// Diagnostic worker. Shipping sessions still use the Python adapter.
final class HadesWorker: WorkerAdapter {
    private let saves: WorkerSave<HadesSaveResources>
    private let catalog: HadesCatalog
    private let profiles: ProfileStore
    private let preferencesPath: URL
    private let recovery: RuntimeRecoveryJournal
    private let presence: HadesPresence
    private var last = HadesPresence.Observation()
    private var preferences = HadesPreferences.defaults

    init(dataDirectory: URL) throws {
        let module = WorkerConfiguration.manifestURL.deletingLastPathComponent()
        catalog = try HadesCatalog(directory: module.appendingPathComponent("backend"))
        saves = try WorkerSave(dataDirectory: dataDirectory, codec: HadesSaveResources(catalog: catalog.resources),
                               provider: HadesSaveProvider())
        profiles = HadesPreferences.profiles(in: dataDirectory.appendingPathComponent("profiles"))
        preferencesPath = dataDirectory.appendingPathComponent("preferences.json")
        recovery = RuntimeRecoveryJournal(path: dataDirectory.appendingPathComponent("runtime-request.json"),
                                          codec: JournalFormat.singleRequest(version: 2))
        guard let home = ProcessInfo.processInfo.environment["HOME"] else { throw BackendTargetError.invalidManifest }
        presence = try HadesPresence(manifest: WorkerConfiguration.manifestURL, home: URL(fileURLWithPath: home))
        reload()
    }

    private func reload() {
        // Read-only observation uses neutral values for an unreadable document.
        // No partial update may ever be saved from that projection.
        do { preferences = try HadesPreferences.load(at: preferencesPath) }
        catch {
            FileHandle.standardError.write(Data("Hades preferences unavailable: \(error)\n".utf8))
            preferences = HadesPreferences.defaults
        }
    }

    func dispatch(_ command: String, params: [String: Any], requestID: String) throws -> WorkerReply {
        if command.hasPrefix("core.save.") || command.hasPrefix("save_editor_") {
            return WorkerReply(try saves.hades(command, params: params))
        }
        switch SelectedWorkerCommand(rawValue: command) {
        case .catalog: return WorkerReply(try catalog.reply(params))
        case .reloadPreferences, .status:
            if command == SelectedWorkerCommand.reloadPreferences.rawValue { reload() }
            last = try presence.observe()
            return last.reply(preferences: preferences, recovery: describeRecovery())
        case .observeStatus where params["diagnostics"] as? Bool != true:
            let current = try presence.observe()
            return current.reply(preferences: preferences, recovery: describeRecovery(observing: current.lifetime))
        case .listProfiles:
            do { return WorkerReply(["profiles": try profiles.list()]) }
            catch { throw WorkerFailure("profile_read_failed", "hades.error.profileReadFailed", diagnostic: String(describing: error)) }
        case nil: throw WorkerFailure.invalid("Unknown Hades command")
        default:
            throw WorkerFailure("operation_failed", "host.backend.error.operationFailed",
                                diagnostic: "Hades Swift worker does not implement \(command) yet.")
        }
    }

    private func describeRecovery(observing lifetime: ProcessLifetime? = nil) -> [String: Any]? {
        do { return try recovery.describe(observing: lifetime) }
        catch { return ["outcome": "unavailable", "presentation": "hades.error.recoveryFailed"] }
    }

    func stateForError() -> WorkerReply? {
        last.reply(preferences: preferences, recovery: describeRecovery(), error: true)
    }

    func close() { saves.editor.close() }
}
