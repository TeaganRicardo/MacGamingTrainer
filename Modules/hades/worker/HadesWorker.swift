import Foundation

typealias SelectedWorkerAdapter = HadesWorker

/// Diagnostic worker. Shipping sessions still use the Python adapter.
final class HadesWorker: WorkerAdapter {
    private let catalog: HadesCatalog
    private let profiles: ProfileStore
    private let preferencesPath: URL
    private let recovery: RuntimeRecoveryJournal
    private var preferences: [String: Any]

    init(dataDirectory: URL) throws {
        let module = WorkerConfiguration.manifestURL.deletingLastPathComponent()
        catalog = try HadesCatalog(directory: module.appendingPathComponent("backend"))
        profiles = HadesPreferences.profiles(in: dataDirectory.appendingPathComponent("profiles"))
        preferencesPath = dataDirectory.appendingPathComponent("preferences.json")
        recovery = RuntimeRecoveryJournal(path: dataDirectory.appendingPathComponent("runtime-request.json"),
                                          codec: JournalFormat.singleRequest(version: 2))
        // Read-only observation uses neutral values for an unreadable document.
        // No partial update may ever be saved from that projection.
        do { preferences = try HadesPreferences.load(at: preferencesPath) }
        catch {
            FileHandle.standardError.write(Data("Hades preferences unavailable: \(error)\n".utf8))
            preferences = HadesPreferences.defaults
        }
    }

    func dispatch(_ command: String, params: [String: Any], requestID: String) throws -> WorkerReply {
        switch SelectedWorkerCommand(rawValue: command) {
        case .catalog: return WorkerReply(try catalog.reply(params))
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
        let receipt = describeRecovery()
        var state = HadesPreferences.detached(preferences)
        state["version"] = ""
        state["releaseMetadataWarnings"] = [String]()
        state["status"] = receipt == nil ? "disconnected" : "restart_required"
        state["recovery"] = receipt as Any
        return WorkerReply(state, target: ["kind": "observation"])
    }

    func close() {}
}
